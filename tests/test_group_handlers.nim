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

## Tests of mode handlers, compiled as one program.

{.push warning[UnusedImport]: off.}
import
  ./[
    test_backup_manager_handler, test_bookmark_manager_handler,
    test_buffer_manager_handler, test_callhierarchy_handler, test_debug_handler,
    test_diff_viewer_handler, test_documentsymbol_handler, test_help_handler,
    test_invalid_byte_containment, test_list_mode_handlers, test_mode_result_helpers,
    test_operator_driver, test_recent_file_mode_handler, test_references_handler,
    test_repeat_command,
  ]
{.pop.}
