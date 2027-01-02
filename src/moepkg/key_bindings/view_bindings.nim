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

## Built-in keys of the listings shown in Normal mode. They hide the Normal mode
## ones, as the `<buffer>` mappings of Vim's help and netrw do. The other keys
## are Normal mode's.

import ../modes
import ./registry

const ViewBindings*: seq[tuple[view: ModeStateKind, key, cmd: string]] = @[
  (mskFiler, "Enter", "filer-select"),
  (mskFiler, "l", "filer-select"),
  (mskFiler, "v", "filer-vsplit"),
  (mskFiler, "h", "filer-hsplit"),
  (mskFiler, "i", "filer-info"),
  (mskFiler, ".", "filer-toggle-hidden"),
  (mskFiler, "D", "filer-delete"),
  (mskHelp, "q", "viewer-quit"),
  (mskHelp, "}", "help-section-next"),
  (mskHelp, "{", "help-section-prev"),
  (mskLogViewer, "q", "viewer-quit"),
  (mskLogViewer, "r", "log-refresh"),
  (mskBufferManager, "q", "viewer-quit"),
  (mskBufferManager, "Escape", "viewer-quit"),
  (mskBufferManager, "Enter", "buffer-manager-select"),
  (mskBufferManager, "o", "buffer-manager-select"),
  (mskBufferManager, "D", "buffer-manager-delete"),
  (mskBookmarkManager, "q", "viewer-quit"),
  (mskBookmarkManager, "Escape", "viewer-quit"),
  (mskBookmarkManager, "Enter", "bookmark-manager-select"),
  (mskBookmarkManager, "D", "bookmark-manager-delete"),
  (mskBackupManager, "q", "viewer-quit"),
  (mskBackupManager, "Enter", "backup-manager-select"),
  (mskBackupManager, "R", "backup-manager-restore"),
  (mskBackupManager, "D", "backup-manager-delete"),
  (mskBackupManager, "r", "backup-manager-refresh"),
  (mskRecoveryManager, "q", "viewer-quit"),
  (mskRecoveryManager, "R", "recovery-manager-restore"),
  (mskRecoveryManager, "x", "recovery-manager-toggle-reviewed"),
  (mskRecoveryManager, "D", "recovery-manager-discard"),
  (mskRecoveryManager, "r", "recovery-manager-refresh"),
  (mskRecentFile, "q", "viewer-quit"),
  (mskRecentFile, "Enter", "recent-file-select"),
  (mskDiffViewer, "q", "viewer-quit"),
  (mskDiffViewer, "Escape", "viewer-quit"),
  (mskDiffViewer, "s", "diff-viewer-toggle-view"),
  (mskDiffViewer, "w", "diff-viewer-toggle-word"),
  (mskReferences, "q", "viewer-quit"),
  (mskReferences, "Escape", "viewer-quit"),
  (mskReferences, "Enter", "references-select"),
  (mskDocumentSymbol, "q", "viewer-quit"),
  (mskDocumentSymbol, "Escape", "viewer-quit"),
  (mskDocumentSymbol, "Enter", "document-symbols-select"),
  (mskCallHierarchy, "q", "viewer-quit"),
  (mskCallHierarchy, "Escape", "viewer-quit"),
  (mskCallHierarchy, "Enter", "call-hierarchy-select"),
  (mskCallHierarchy, "i", "call-hierarchy-incoming"),
  (mskCallHierarchy, "o", "call-hierarchy-outgoing"),
  (mskDebug, "q", "viewer-quit"),
]

proc bindViews*(registry: KeyBindingRegistry) =
  ## Apply the built-in keys of the listings.
  for (view, key, cmd) in ViewBindings:
    registry.bindViewKey(view, key, cmd)
