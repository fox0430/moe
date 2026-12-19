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

## Key combinations and what Insert mode records of them, kept out of
## `key_bindings/registry` so `types` need not import the binding tables.

import std/options

import fold_join
export fold_join

type
  ## Key modifiers that can be combined
  KeyModifier* = enum
    kmNone
    kmCtrl
    kmAlt
    kmShift
    kmMeta

  ## A key combination with potential modifiers
  ## We store the key as char and special key kind separately
  ## to avoid direct dependency on celina.Key type
  SpecialKey* = enum
    skNone
    skEnter
    skTab
    skBackTab
    skBackspace
    skDelete
    skEscape
    skUp
    skDown
    skLeft
    skRight
    skPageUp
    skPageDown
    skHome
    skEnd
    skFunction

  KeyCombo* = object
    case isSpecial*: bool
    of true:
      special*: SpecialKey
      fnNum*: int ## For function keys
    of false:
      char*: string
    modifiers*: set[KeyModifier]

  TypedInputKind* = enum
    tiKey # A key, typed again as it was
    tiText # Text that came in otherwise (a paste, a completion)
    tiRight
      # A step right that stays in the typing, as Vim's <C-g>U<Right> (a
      # closing character stepped over)
    tiReindent
      # The cursor's line takes its closer's indent again, as smartIndent does
      # for a closer typed first on the line

  TypedInput* = object ## One thing typed in Insert mode
    case kind*: TypedInputKind
    of tiKey:
      key*: KeyCombo
      does*: Option[SpecialKey]
        # The key whose edit it made, when bound to another's (`insert-newline`)
      tookCloser*: bool # A Backspace that took the closer after the cursor too
      splitPair*: bool # An Enter that put the closer on a line of its own too
    of tiRight, tiReindent:
      discard
    of tiText:
      removeBefore*: int # Characters before the cursor the text replaces
      removeAfter*: int # and after it
      isBackspace*: bool
        # Replace's Backspace, which counts even first in a record, unlike a
        # snippet's default taken out
      text*: string
      cursorAt*: int # Characters into `text` the cursor ends up at
      foldJoin*: FoldJoin
