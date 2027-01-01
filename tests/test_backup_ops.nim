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

## Tests for backup_ops.nim

import std/[unittest, strutils]

import ../src/moepkg/buffer/atomic_write
import ../src/moepkg/command_handlers/backup_ops {.all.}

suite "backup_ops: restore failure message":
  test "a file that moved during the restore is not answered with :w!":
    for error in [TargetChangedErrorMsg, FileAppearedErrorMsg]:
      let msg = restoreFailureMessage(error)
      check ":w!" notin msg
      check ":e!" in msg
      check "Close the backup manager" in msg

  test "other errors are shown as they are":
    check restoreFailureMessage("the file is read-only") == "the file is read-only"
