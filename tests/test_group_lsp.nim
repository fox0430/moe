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

## Tests of LSP requests from the editor, compiled as one program.

{.push warning[UnusedImport]: off.}
import
  ./[
    test_editor_documentlink, test_editor_documentsymbol, test_editor_inlayhint,
    test_editor_lsp_gates, test_editor_lsp_rename, test_editor_signaturehelp,
    test_lsp_hover_generation, test_lsp_request_context,
    test_lsp_semantictokens_debounce_split, test_lsp_signaturehelp_context,
  ]
{.pop.}
