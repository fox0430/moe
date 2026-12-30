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

## A popup dimension as the config writes it: terminal cells, or a share of the
## screen.

import std/[options, strutils]

type
  PopupSize* = object
    value*: int ## Cells, or percent of the screen
    isPercent*: bool

  PopupSizes* = object ## Sizes as configured in one place, 0 for those left out
    maxHeight*, minWidth*, maxWidth*: PopupSize

  PopupLimits* = object ## Configured sizes of a popup, without its border
    own*: PopupSizes ## Of the popup itself; these win
    shared*: PopupSizes ## Of `[PopupWindow]`

const PopupSizeExpected* =
  "an unquoted integer of cells or a string from \"1%\" to \"100%\""

func cellSize*(cells: int): PopupSize =
  PopupSize(value: cells)

func percentSize*(percent: int): PopupSize =
  PopupSize(value: percent, isPercent: true)

func isSet*(size: PopupSize): bool =
  size.value > 0

func orElse*(size, fallback: PopupSize): PopupSize =
  ## `size`, or `fallback` when it is 0.
  if size.isSet: size else: fallback

func maxHeight*(limits: PopupLimits): PopupSize =
  limits.own.maxHeight.orElse(limits.shared.maxHeight)

func minWidth*(limits: PopupLimits): PopupSize =
  limits.own.minWidth.orElse(limits.shared.minWidth)

func maxWidth*(limits: PopupLimits): PopupSize =
  limits.own.maxWidth.orElse(limits.shared.maxWidth)

func `$`*(size: PopupSize): string =
  if size.isPercent:
    $size.value & "%"
  else:
    $size.value

func parsePopupSize*(text: string, minCells: int = 0): Option[PopupSize] =
  ## Read `"20"` or `"50%"`; none for anything else, or for fewer cells than
  ## `minCells`.
  let
    s = text.strip
    isPercent = s.endsWith('%')
    value =
      try:
        parseInt(
          if isPercent:
            s[0 ..^ 2]
          else:
            s
        )
      except ValueError:
        return none(PopupSize)
  if isPercent:
    if value in 1 .. 100:
      return some(percentSize(value))
  elif value >= minCells:
    return some(cellSize(value))

func toCells*(size: PopupSize, screenCells: int): int =
  ## The size on a screen of `screenCells`, and no more than those. A share is
  ## at least one cell.
  if size.isPercent:
    max(1, screenCells * size.value div 100)
  else:
    min(size.value, screenCells)
