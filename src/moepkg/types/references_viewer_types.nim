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

## Lightweight type definitions for the references viewer.
##
## Split out from `references_viewer` so that `types`, which only needs the
## State type, does not depend on the viewer module and risk an import cycle.

type
  ReferenceItem* = object
    path*: string # File path
    line*: int # Line number (0-indexed)
    column*: int # Column number (0-indexed)
    text*: string # Optional context text

  ReferencesViewerState* = ref object
    ## The listed locations. The one chosen is the cursor's.
    items*: seq[ReferenceItem]
    title*: string ## What they are: "References", "Definitions", ...
    openWindowOnJump*: bool
      ## Jump into a new vertical split window instead of the current one (goto
      ## features' openWindow option).
