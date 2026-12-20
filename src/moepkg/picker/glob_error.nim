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

## Formats shirabe glob errors for globs from the configuration.

import std/strutils

const
  GlobErrorStart = "error parsing glob '"
  GlobErrorStartPrefixed = GlobErrorStart & "!"

proc globErrorReason*(msg: string): string =
  ## Quote the glob as written, without the `!` added for an exclusion.
  if msg.startsWith(GlobErrorStartPrefixed):
    GlobErrorStart & msg[GlobErrorStartPrefixed.len .. ^1]
  else:
    msg
