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

import std/unittest
import ../src/moepkg/picker/nav

suite "picker/nav - pickerEnsureVisible":
  test "scrolls up when selectedIndex < topLine":
    var topLine = 5
    pickerEnsureVisible(2, topLine, 10)
    check topLine == 2

  test "scrolls down when selectedIndex past viewport":
    var topLine = 0
    pickerEnsureVisible(12, topLine, 10)
    check topLine == 3 # 12 - 10 + 1

  test "no-op when in viewport":
    var topLine = 5
    pickerEnsureVisible(8, topLine, 10)
    check topLine == 5

  test "no-op when selectedIndex equals topLine":
    var topLine = 5
    pickerEnsureVisible(5, topLine, 10)
    check topLine == 5

  test "selectedIndex at last visible row stays put":
    var topLine = 0
    pickerEnsureVisible(9, topLine, 10) # rows 0..9 visible
    check topLine == 0

  test "zero viewportHeight does not infinite-loop":
    var topLine = 0
    pickerEnsureVisible(5, topLine, 0)
    check topLine == 0

  test "clamps topLine to 0 if it would be negative":
    var topLine = -1
    pickerEnsureVisible(0, topLine, 10)
    check topLine == 0
