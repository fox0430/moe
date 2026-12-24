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

## The indent settings a language brings, as Vim's ftplugins do.

import std/options

import syntax/tokenizer

type LanguageIndent* = object
  expandTab*: Option[bool]
  shiftWidth*: Option[int] ## 0 follows 'tabstop'. 'softtabstop' follows it.

func languageIndent*(language: SourceLanguage, recommended: bool): LanguageIndent =
  ## What `language` sets over the global config; with `recommended` off, only
  ## what its syntax demands. 'tabstop' is left alone, so that the tabs a file
  ## already has keep their width.
  if language == langYaml:
    # A tab is a syntax error there, so Vim sets it in either case.
    result.expandTab = some(true)
  if not recommended:
    return
  case language
  of langNim:
    # Not in Vim's ftplugin, but the compiler takes no tab.
    result.expandTab = some(true)
  of langPython, langRust:
    result = LanguageIndent(expandTab: some(true), shiftWidth: some(4))
  of langYaml:
    result.shiftWidth = some(2)
  of langGo:
    result = LanguageIndent(expandTab: some(false), shiftWidth: some(0))
  else:
    discard
