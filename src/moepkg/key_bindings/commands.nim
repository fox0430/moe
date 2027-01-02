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

## Default command registration tables for the key-binding system.
##
## Each table lists the (name, description, ...) of one `Command` kind.
## `registerAllCommands` iterates over the tables and builds the corresponding
## `Command` variants. This keeps `setupDefaultBindings` in `key_bindings.nim`
## free of the 183 hand-written `registerCommand` calls it used to contain.

import std/[tables, options, strutils]

import ../[types, modes, command_config, command_line]
import ./[registry, window_commands]

export window_commands

const MotionCommands: seq[tuple[name, desc: string, motion: Motion]] = @[
  ("move-left", "Move cursor left", Motion.Left),
  (
    "move-backspace", "Move cursor left, wrapping to the previous line",
    Motion.Backspace,
  ),
  ("move-right", "Move cursor right", Motion.Right),
  ("move-up", "Move cursor up", Motion.Up),
  ("move-down", "Move cursor down", Motion.Down),
  (
    "move-up-screen-line", "Move cursor up a screen line (a row of a wrapped line)",
    Motion.ScreenLineUp,
  ),
  (
    "move-down-screen-line", "Move cursor down a screen line (a row of a wrapped line)",
    Motion.ScreenLineDown,
  ),
  ("line-home", "Move to beginning of line", Motion.Home),
  (
    "line-first-non-blank", "Move to first non-whitespace character",
    Motion.FirstNonBlank,
  ),
  (
    "linewise-first-non-blank",
    "Move count-1 lines down to the first non-whitespace character (linewise)",
    Motion.LinewiseFirstNonBlank,
  ),
  ("line-last-non-blank", "Move to last non-whitespace character", Motion.LastNonBlank),
  ("line-end", "Move to end of line", Motion.End),
  ("goto-first-line", "Go to first line", Motion.FirstLine),
  ("goto-last-line", "Go to last line", Motion.LastLine),
  ("viewport-high", "Move to top of viewport", Motion.ViewportHigh),
  ("viewport-middle", "Move to middle of viewport", Motion.ViewportMiddle),
  ("viewport-low", "Move to bottom of viewport", Motion.ViewportLow),
  (
    "next-line-first-non-blank", "Move to next line's first non-whitespace character",
    Motion.NextLineFirstNonBlank,
  ),
  (
    "previous-line-first-non-blank",
    "Move to previous line's first non-whitespace character",
    Motion.PreviousLineFirstNonBlank,
  ),
  ("word-forward", "Move to start of next word", Motion.WordForward),
  ("word-backward", "Move to start of previous word", Motion.WordBackward),
  ("word-end", "Move to end of next word", Motion.WordEnd),
  ("word-end-backward", "Move to end of previous word", Motion.WordEndBackward),
  ("wide-word-forward", "Move to start of next WORD", Motion.WideWordForward),
  ("wide-word-backward", "Move to start of previous WORD", Motion.WideWordBackward),
  ("wide-word-end", "Move to end of next WORD", Motion.WideWordEnd),
  ("wide-word-end-backward", "Move to end of previous WORD", Motion.WideWordEndBackward),
  ("paragraph-forward", "Move to next paragraph", Motion.ParagraphForward),
  ("paragraph-backward", "Move to previous paragraph", Motion.ParagraphBackward),
  ("match-bracket", "Jump to matching bracket (%)", Motion.MatchBracket),
  ("goto-column", "Move to screen column", Motion.ScreenColumn),
  ("repeat-find", "Repeat last f/F/t/T", Motion.RepeatFind),
  ("repeat-find-reverse", "Repeat last f/F/t/T reversed", Motion.RepeatFindReverse),
]

const VisualMotionCommands: seq[tuple[name, desc: string, motion: Motion]] = @[
  ("visual-move-left", "Move left in visual mode", Motion.Left),
  (
    "visual-move-backspace", "Move left in visual mode, wrapping to the previous line",
    Motion.Backspace,
  ),
  ("visual-move-right", "Move right in visual mode", Motion.Right),
  ("visual-move-up", "Move up in visual mode", Motion.Up),
  ("visual-move-down", "Move down in visual mode", Motion.Down),
  ("visual-move-home", "Move to beginning of line in visual mode", Motion.Home),
  ("visual-move-end", "Move to end of line in visual mode", Motion.End),
  (
    "visual-move-firstnonblank", "Move to first non-blank character in visual mode",
    Motion.FirstNonBlank,
  ),
  ("visual-move-firstline", "Move to first line in visual mode", Motion.FirstLine),
  ("visual-move-lastline", "Move to last line in visual mode", Motion.LastLine),
  ("visual-move-word", "Move to next word in visual mode", Motion.WordForward),
  ("visual-move-word-back", "Move to previous word in visual mode", Motion.WordBackward),
  ("visual-move-word-end", "Move to end of word in visual mode", Motion.WordEnd),
  (
    "visual-move-word-end-backward", "Move to end of previous word in visual mode",
    Motion.WordEndBackward,
  ),
  (
    "visual-move-paragraph-forward", "Move to next paragraph in visual mode",
    Motion.ParagraphForward,
  ),
  (
    "visual-move-paragraph-backward", "Move to previous paragraph in visual mode",
    Motion.ParagraphBackward,
  ),
] ## Names Visual mode had for these motions, which existing configs bind

const ScrollCommands: seq[tuple[name, desc, commandId: string]] = @[
  ("page-up", "Scroll page up", "scroll.page.up"),
  ("page-down", "Scroll page down", "scroll.page.down"),
  ("half-page-up", "Scroll half page up", "scroll.halfpage.up"),
  ("half-page-down", "Scroll half page down", "scroll.halfpage.down"),
]
  ## Scrolls that take the cursor along, which no operator acts over (`d<C-d>`
  ## cancels the `d`)

func withWindowCommands(
    commands: seq[tuple[name, desc, commandId: string]]
): seq[tuple[name, desc, commandId: string]] =
  result = commands
  for c in WindowSecondKeyCommands & TabPageCommands:
    result.add (c.name, c.desc, c.commandId)

const ActionCommands: seq[tuple[name, desc, commandId: string]] = @[
  ("undo", "Undo last change", "edit.undo"),
  ("redo", "Redo last undone change", "edit.redo"),
  (
    "increment-number",
    "Increment the number at or after cursor by count times the argument (1 if none)",
    "edit.increment",
  ),
  (
    "decrement-number",
    "Decrement the number at or after cursor by count times the argument (1 if none)",
    "edit.decrement",
  ),
  ("jump-back", "Jump to previous position in jump list", "jump.back"),
  ("jump-forward", "Jump to next position in jump list", "jump.forward"),
  ("changelist-prev", "Jump to previous change position", "changelist.prev"),
  ("changelist-next", "Jump to next change position", "changelist.next"),
  ("help-section-next", "Next section of the help", "help.section.next"),
  ("help-section-prev", "Previous section of the help", "help.section.prev"),
  (
    "filer-select", "Open the file or directory under the cursor in the filer",
    "filer.select",
  ),
  (
    "filer-vsplit", "Open the file under the cursor in the filer in a vertical split",
    "filer.vsplit",
  ),
  (
    "filer-hsplit", "Open the file under the cursor in the filer in a horizontal split",
    "filer.hsplit",
  ),
  ("filer-info", "Show details of the file under the cursor in the filer", "filer.info"),
  (
    "filer-toggle-hidden", "Show or hide the hidden files in the filer",
    "filer.toggle.hidden",
  ),
  (
    "filer-delete", "Delete the file or directory under the cursor in the filer",
    "filer.delete",
  ),
  (
    "buffer-manager-select", "Open the buffer under the cursor in the buffer manager",
    "buffer.manager.select",
  ),
  (
    "buffer-manager-delete", "Delete the buffer under the cursor in the buffer manager",
    "buffer.manager.delete",
  ),
  (
    "bookmark-manager-select",
    "Jump to the bookmark under the cursor in the bookmark manager",
    "bookmark.manager.select",
  ),
  (
    "bookmark-manager-delete",
    "Delete the bookmark under the cursor in the bookmark manager",
    "bookmark.manager.delete",
  ),
  (
    "backup-manager-select",
    "Show the diff with the backup under the cursor in the backup manager",
    "backup.manager.select",
  ),
  (
    "backup-manager-restore",
    "Restore the backup under the cursor in the backup manager",
    "backup.manager.restore",
  ),
  (
    "backup-manager-delete", "Delete the backup under the cursor in the backup manager",
    "backup.manager.delete",
  ),
  (
    "backup-manager-refresh", "Read the backups again in the backup manager",
    "backup.manager.refresh",
  ),
  (
    "recovery-manager-restore",
    "Restore the preserved copy under the cursor in the recovery manager",
    "recovery.manager.restore",
  ),
  (
    "recovery-manager-toggle-reviewed",
    "Mark the preserved copy under the cursor reviewed, or not, in the recovery manager",
    "recovery.manager.toggle.reviewed",
  ),
  (
    "recovery-manager-discard",
    "Discard the preserved copy under the cursor in the recovery manager, once D answers the question it asks",
    "recovery.manager.discard",
  ),
  (
    "recovery-manager-refresh",
    "Read the preserved copies again in the recovery manager",
    "recovery.manager.refresh",
  ),
  (
    "recent-file-select", "Open the file under the cursor in the recent files",
    "recent.file.select",
  ),
  (
    "diff-viewer-toggle-view", "Toggle unified/side-by-side in the diff viewer",
    "diff.viewer.toggle.view",
  ),
  (
    "diff-viewer-toggle-word", "Toggle the word highlight in the diff viewer",
    "diff.viewer.toggle.word",
  ),
  (
    "references-select", "Jump to the location under the cursor in the references",
    "references.select",
  ),
  (
    "document-symbols-select",
    "Jump to the symbol under the cursor in the document symbols",
    "document.symbols.select",
  ),
  (
    "call-hierarchy-select",
    "Jump to the function under the cursor in the call hierarchy",
    "call.hierarchy.select",
  ),
  (
    "call-hierarchy-incoming",
    "List the callers of the function under the cursor in the call hierarchy",
    "call.hierarchy.incoming",
  ),
  (
    "call-hierarchy-outgoing",
    "List what the function under the cursor calls in the call hierarchy",
    "call.hierarchy.outgoing",
  ),
  ("bookmark-toggle", "Toggle bookmark on current line", "bookmark.toggle"),
  ("bookmark-next", "Jump to next bookmark", "bookmark.next"),
  ("bookmark-prev", "Jump to previous bookmark", "bookmark.prev"),
  ("bookmark-clear", "Clear all bookmarks in current buffer", "bookmark.clear"),
  ("clipboard-copy", "Copy selected text to system clipboard", "edit.copy"),
  (
    "clipboard-paste",
    "Paste the system clipboard before the cursor or over the selection (as \"+P)",
    "edit.paste",
  ),
  ("clipboard-cut", "Cut selected text to system clipboard", "edit.cut"),
  ("save", "Save file", "file.save"),
  ("save-and-quit", "Save file and close the window (as :wq)", "file.save.and.quit"),
  (
    "save-if-modified-and-quit", "Save file if modified and close the window (as :x)",
    "file.save.if.modified.and.quit",
  ),
  ("quit-force", "Quit without saving", "file.quit.force"),
  ("close-window-force", "Close window without saving (as :q!)", "window.close.force"),
  ("macro-record", "Start/stop macro recording", "macro.record"),
  ("file-open", "Open file (enter filer)", "filer.open"),
  ("file-new", "Create new empty buffer", "file.new"),
  ("file-close", "Close current buffer", "file.close"),
  ("filer-open", "Open file explorer", "filer.open"),
  ("repeat-last-change", "Repeat last change", "edit.repeat"),
  ("end-command", "End the command being built", "edit.end.command"),
  ("redraw", "Clear and redraw the screen", "view.redraw"),
  ("background", "Suspend moe to the shell", "editor.background"),
  ("open-line-below", "Open new line below and enter insert mode", "insert.line.below"),
  ("open-line-above", "Open new line above and enter insert mode", "insert.line.above"),
  ("append", "Append after cursor", "insert.append"),
  ("append-end", "Append at end of line", "insert.append.end"),
  (
    "insert-first-non-blank", "Insert at first non-blank character",
    "insert.first.non.blank",
  ),
  (
    "insert-backspace", "Delete character before cursor (insert mode)",
    "insert.backspace",
  ),
  (
    "insert-delete",
    "Delete character at cursor, or join the next line at the end (insert mode)",
    "insert.delete",
  ),
  ("insert-newline", "Insert newline (insert mode)", "insert.newline"),
  ("visual-delete", "Delete visual selection", "visual.delete"),
  (
    "visual-delete-lines", "Delete selected lines, or the block in Visual Block",
    "visual.delete.lines",
  ),
  (
    "visual-delete-to-end",
    "Delete selected lines, or the block to each line's end in Visual Block",
    "visual.delete.to.end",
  ),
  ("visual-yank", "Yank visual selection", "visual.yank"),
  (
    "visual-yank-lines", "Yank selected lines, or the block in Visual Block",
    "visual.yank.lines",
  ),
  ("visual-indent", "Indent visual selection", "visual.indent"),
  ("visual-dedent", "Dedent visual selection", "visual.dedent"),
  ("visual-lowercase", "Convert visual selection to lowercase", "visual.lowercase"),
  ("visual-uppercase", "Convert visual selection to uppercase", "visual.uppercase"),
  ("visual-toggle-case", "Toggle case of visual selection", "visual.togglecase"),
  ("visual-joinlines", "Join lines in visual selection", "visual.joinlines"),
  ("visual-filter", "Filter selected lines through a command", "visual.filter"),
  (
    "visual-swap-selection", "Swap cursor to other end of selection",
    "visual.swap.selection",
  ),
  ("visual-to-insert", "Enter insert mode from visual selection", "visual.to.insert"),
  ("visual-change", "Delete selection and enter insert mode", "visual.change"),
  ("visual-change-lines", "Change selected lines", "visual.change.lines"),
  (
    "visual-change-to-end",
    "Change selected lines, or the block to each line's end in Visual Block",
    "visual.change.to.end",
  ),
  ("visual-block-append", "Append after visual block selection", "visual.block.append"),
  ("visual-paste", "Delete selection and paste register content", "visual.paste"),
  (
    "visual-paste-before", "Delete selection and paste, keeping the registers",
    "visual.paste.before",
  ),
  (
    "visual-paste-end", "Delete selection, paste, and leave cursor after pasted text",
    "visual.paste.end",
  ),
  (
    "visual-paste-before-end",
    "Delete selection, paste, and leave cursor after pasted text (lines go above a block)",
    "visual.paste.before.end",
  ),
  ("visual-reselect", "Reselect the previous visual area", "visual.reselect"),
  (
    "visual-increment-number",
    "Increment the first number on each selected line by count times the argument (1 if none)",
    "visual.increment",
  ),
  (
    "visual-decrement-number",
    "Decrement the first number on each selected line by count times the argument (1 if none)",
    "visual.decrement",
  ),
  (
    "visual-increment-progressive",
    "Increment the numbers on the selected lines by N, 2*N, ..., N being count times the argument (1 if none)",
    "visual.increment.progressive",
  ),
  (
    "visual-decrement-progressive",
    "Decrement the numbers on the selected lines by N, 2*N, ..., N being count times the argument (1 if none)",
    "visual.decrement.progressive",
  ),
].withWindowCommands()

const SearchCommands: seq[tuple[name, desc, commandId: string]] = @[
  ("search-next", "Repeat the last search", "search.next"),
  ("search-prev", "Repeat the last search the other way", "search.prev"),
  (
    "search-word-forward", "Search for word under cursor forward (*)",
    "search.word.forward",
  ),
  (
    "search-word-backward", "Search for word under cursor backward (#)",
    "search.word.backward",
  ),
  (
    "search-word-forward-partial",
    "Search for word under cursor forward, also inside words (g*)",
    "search.word.forward.partial",
  ),
  (
    "search-word-backward-partial",
    "Search for word under cursor backward, also inside words (g#)",
    "search.word.backward.partial",
  ),
  ("search-next-select", "Select next search match (gn)", "search.next.select"),
  ("search-prev-select", "Select previous search match (gN)", "search.prev.select"),
] ## Actions a waiting operator acts over (`dn`, `d*`, `dgn`)

func actionCommandId*(name: string): Option[string] =
  ## CommandId for an ActionCommands entry, or none when unknown.
  for (n, _, commandId) in ActionCommands:
    if n == name:
      return some(commandId)
  none(string)

const CustomCommands: seq[tuple[name, desc, commandId: string]] = @[
  ("delete-word", "Delete word", "delete.word"),
  ("delete-line", "Delete line", "delete.line"),
  ("yank-line", "Yank (copy) line", "yank.line"),
  ("paste-after", "Paste after cursor", "paste.after"),
  ("paste-before", "Paste before cursor", "paste.before"),
  (
    "paste-after-end", "Paste after cursor and leave cursor after pasted text",
    "paste.after.end",
  ),
  (
    "paste-before-end", "Paste before cursor and leave cursor after pasted text",
    "paste.before.end",
  ),
  ("join-lines", "Join count lines, at least two", "join.lines"),
  (
    "show-char-info", "Show ASCII/Unicode value of character under cursor",
    "show.char.info",
  ),
  ("lsp-goto-definition", "Go to definition (LSP)", "lsp.goto.definition"),
  ("lsp-find-references", "Find all references (LSP)", "lsp.find.references"),
  (
    "lsp-codelens-execute", "Execute CodeLens on current line (LSP)",
    "lsp.codelens.execute",
  ),
  ("lsp-goto-declaration", "Go to declaration (LSP)", "lsp.goto.declaration"),
  (
    "lsp-goto-type-definition", "Go to type definition (LSP)",
    "lsp.goto.type.definition",
  ),
  ("lsp-goto-implementation", "Go to implementation (LSP)", "lsp.goto.implementation"),
  ("lsp-call-hierarchy", "Show call hierarchy (LSP)", "lsp.callhierarchy.incoming"),
  (
    "lsp-call-hierarchy-outgoing", "Show outgoing call hierarchy (LSP)",
    "lsp.callhierarchy.outgoing",
  ),
  ("lsp-hover", "Show hover information (LSP)", "lsp.hover"),
  ("lsp-rename", "Rename symbol (LSP)", "lsp.rename"),
  ("lsp-document-symbol", "Show document symbols (LSP)", "lsp.document.symbol"),
  ("lsp-selection-range", "Expand selection range (LSP)", "lsp.selection.range"),
  ("lsp-document-link", "Follow document link at cursor (LSP)", "lsp.document.link"),
  ("open-uri", "Open URI/file under cursor", "editor.open.uri"),
  (
    "autoindent-line",
    "Auto indent current line by its language's rules, with or without smartIndent",
    "autoindent.line",
  ),
  ("scroll-cursor-top", "Scroll cursor to top of screen", "scroll.cursor.top"),
  ("scroll-cursor-center", "Scroll cursor to center of screen", "scroll.cursor.center"),
  ("scroll-cursor-bottom", "Scroll cursor to bottom of screen", "scroll.cursor.bottom"),
  (
    "scroll-cursor-top-first-non-blank",
    "Scroll cursor to top of screen, to the first non-blank",
    "scroll.cursor.top.firstnonblank",
  ),
  (
    "scroll-cursor-center-first-non-blank",
    "Scroll cursor to center of screen, to the first non-blank",
    "scroll.cursor.center.firstnonblank",
  ),
  (
    "scroll-cursor-bottom-first-non-blank",
    "Scroll cursor to bottom of screen, to the first non-blank",
    "scroll.cursor.bottom.firstnonblank",
  ),
  ("scroll-line-down", "Scroll viewport one line down", "scroll.line.down"),
  ("scroll-line-up", "Scroll viewport one line up", "scroll.line.up"),
  ("fold-open", "Open fold at cursor", "fold.open"),
  ("fold-close", "Close fold at cursor", "fold.close"),
  ("fold-toggle", "Toggle fold at cursor", "fold.toggle"),
  ("fold-open-recursive", "Open folds recursively", "fold.open.recursive"),
  ("fold-close-recursive", "Close folds recursively", "fold.close.recursive"),
  ("fold-toggle-recursive", "Toggle folds recursively", "fold.toggle.recursive"),
  ("fold-open-all", "Open all folds", "fold.open.all"),
  ("fold-close-all", "Close all folds", "fold.close.all"),
  ("fold-none", "Open every fold (nofoldenable)", "fold.none"),
  ("fold-normal", "Show the folds as they were (foldenable)", "fold.normal"),
  ("fold-invert", "Toggle foldenable", "fold.invert"),
  ("fold-reduce", "Raise the fold level by count", "fold.reduce"),
  ("fold-more", "Lower the fold level by count", "fold.more"),
  ("fold-create", "Create fold from selection", "fold.create"),
  ("fold-delete", "Delete fold at cursor", "fold.delete"),
  ("fold-delete-all", "Delete all folds", "fold.delete.all"),
  ("quickrun", "Run current buffer", "quickrun"),
  ("log-refresh", "Refresh the log viewer", "log.refresh"),
  ("viewer-quit", "Close the viewer in the window (filer, help, ...)", "viewer.quit"),
  ("delete-to-end", "Delete to end of line", "operator.delete.to.end"),
  ("change-to-end", "Change to end of line", "operator.change.to.end"),
  ("delete-char", "Delete character at cursor", "delete.char"),
  ("delete-char-before", "Delete character before cursor", "delete.char.before"),
  ("substitute-char", "Substitute character at cursor", "substitute.char"),
  ("substitute-line", "Substitute line", "substitute.line"),
  ("toggle-case", "Toggle case of character at cursor", "toggle.case"),
  ("navigate-git-next", "Next git change", "navigate.git.next"),
  ("navigate-git-prev", "Previous git change", "navigate.git.prev"),
  ("navigate-conflict-next", "Next git merge conflict", "navigate.conflict.next"),
  ("navigate-conflict-prev", "Previous git merge conflict", "navigate.conflict.prev"),
  ("change-word", "Change word", "change.word"),
]

const OperatorCommands: seq[tuple[name, desc, commandId: string]] = @[
  ("operator-delete", "Delete operator", "operator.delete"),
  ("operator-change", "Change operator", "operator.change"),
  ("operator-yank", "Yank operator", "operator.yank"),
  ("operator-indent", "Indent operator", "operator.indent"),
  ("operator-outdent", "Outdent operator", "operator.outdent"),
  ("operator-lowercase", "Lowercase operator", "operator.lowercase"),
  ("operator-uppercase", "Uppercase operator", "operator.uppercase"),
  ("operator-togglecase", "Toggle case operator", "operator.togglecase"),
] ## Operators: one of its own kind goes on to lines (`dd`), another cancels it (`dy`)

const TextObjectCommands: seq[tuple[name, desc, commandId: string]] = @[
  ("textobject-inner", "Inner text object", "textobject.inner"),
  ("textobject-around", "Around text object", "textobject.around"),
  ("textobject-word", "Word text object", "textobject.word"),
  ("textobject-quote-double", "Double quote text object", "textobject.quote.double"),
  ("textobject-quote-single", "Single quote text object", "textobject.quote.single"),
  ("textobject-paren", "Parenthesis text object", "textobject.paren"),
  ("textobject-bracket", "Bracket text object", "textobject.bracket"),
  ("textobject-brace", "Brace text object", "textobject.brace"),
] ## Text objects a waiting operator acts over (`di(`)

const ModeSwitchCommands: seq[tuple[name, desc: string, target: EditorMode]] = @[
  ("switch-to-insert", "Switch to insert mode", EditorMode.Insert),
  ("switch-to-normal", "Switch to normal mode", EditorMode.Normal),
  ("switch-to-visual", "Switch to visual mode", EditorMode.Visual),
  ("switch-to-replace", "Switch to replace mode", EditorMode.Replace),
  ("switch-to-visual-block", "Switch to visual block mode", EditorMode.VisualBlock),
  ("switch-to-visual-line", "Switch to visual line mode", EditorMode.VisualLine),
]

const OverlaySwitchCommands: seq[tuple[name, desc: string, target: OverlayKind]] = @[
  ("switch-to-command", "Switch to command mode", okCommand),
  ("switch-to-search", "Switch to search mode (forward)", okSearch),
  ("switch-to-search-backward", "Switch to search mode (backward)", okSearch),
]

const OperatorPendingCommands: seq[tuple[name, desc, opType: string, reverse: bool]] = @[
  ("mark-set", "Set buffer-local named mark (a-z)", "mark-set", false),
  ("mark-line", "Jump to named mark line", "mark-line", false),
  ("mark-exact", "Jump to named mark position", "mark-exact", false),
  ("macro-play", "Play macro from register", "macro-play", false),
  ("register-select", "Select register for next command", "register-select", false),
  ("find-char", "Find character forward", "find", false),
  ("find-char-backward", "Find character backward", "find", true),
  ("till-char", "Till character forward", "till", false),
  ("till-char-backward", "Till character backward", "till", true),
  ("replace-char", "Replace character", "replace", false),
  (
    "visual-replace-char", "Replace visual selection with character", "visual-replace",
    false,
  ),
  (
    "visual-surround-char", "Surround visual selection with character",
    "visual-surround", false,
  ),
]

proc registerMotionCommands(reg: KeyBindingRegistry) =
  for commands in [MotionCommands, VisualMotionCommands]:
    for (name, desc, motion) in commands:
      reg.registerCommand(
        Command(name: name, description: desc, kind: ctMotion, motion: motion)
      )

proc registerActionCommands(reg: KeyBindingRegistry) =
  for commands in [ActionCommands, SearchCommands, ScrollCommands]:
    for (name, desc, commandId) in commands:
      reg.registerCommand(
        Command(
          name: name, description: desc, kind: ctAction, commandId: commandId, args: @[]
        )
      )

proc registerCustomCommands(reg: KeyBindingRegistry) =
  for (commands, kind) in [
    (CustomCommands, ctCustom),
    (OperatorCommands, ctOperator),
    (TextObjectCommands, ctTextObject),
  ]:
    for (name, desc, commandId) in commands:
      var command = Command(name: name, description: desc, kind: kind)
      command.commandId = commandId
      reg.registerCommand(command)

proc registerModeSwitchCommands(reg: KeyBindingRegistry) =
  for (name, desc, target) in ModeSwitchCommands:
    reg.registerCommand(
      Command(name: name, description: desc, kind: ctModeSwitch, targetMode: target)
    )

proc registerOverlaySwitchCommands(reg: KeyBindingRegistry) =
  for (name, desc, target) in OverlaySwitchCommands:
    reg.registerCommand(
      Command(
        name: name, description: desc, kind: ctOverlaySwitch, targetOverlay: target
      )
    )

proc registerOperatorPendingCommands(reg: KeyBindingRegistry) =
  for (name, desc, opType, reverse) in OperatorPendingCommands:
    reg.registerCommand(
      Command(
        name: name,
        description: desc,
        kind: ctOperatorPending,
        operatorType: opType,
        reverse: reverse,
        targetChar: "",
      )
    )

proc execCmdlineCommand(alias: KeyMappableCommandAlias): Command =
  Command(
    name: alias.name,
    description: alias.description,
    kind: ctAction,
    commandId: ExecCmdlinePrefix & alias.cmdlineName,
    args: @[],
  )

proc cmdlineAliasCommand*(name: string): Option[Command] =
  ## The command that runs the `:` command a keymap `name` stands for, even
  ## when a command of its own has the name: `save` is also `:w`.
  for alias in keyMappableCommandModeAliases:
    if alias.name == name:
      return some(alias.execCmdlineCommand)
  none(Command)

const ExActionOfCommand = {
  "file.save": claSave,
  "file.save.and.quit": claSaveAndQuit,
  "file.save.if.modified.and.quit": claSaveIfModifiedAndQuit,
  "file.close": claBufferDelete,
  "window.close": claClose,
  "window.quit": claQuit,
}.toTable ## Commands with an id of their own that do what a `:` command does.

proc exCommand(
    command: Command, mode: EditorMode, parser: CommandLineParser
): Option[tuple[action: CommandLineAction, args: seq[string]]] =
  ## What `command` runs in `mode` as a `:` command, by the names `parser` knows.
  if command.isExecCmdline:
    let
      line = command.execLine
      parsed = parser.parseCommandLine(line.text)
      action = parsed.abbreviatedAction.get(parsed.action)
    var args = parsed.args & line.args
    if action in {claTerminal, claBufferDelete} and args.len > 1:
      # One shell command line or buffer name, however it is split.
      args = @[args.join(" ")]
    if action != claUnknown:
      return some((action, args))
  elif command.args.len == 0 and command.commandId in ExActionOfCommand and
      mode notin {EditorMode.Insert, EditorMode.Replace}:
    # Insert and Replace run only the `:` form.
    return some((ExActionOfCommand[command.commandId], newSeq[string]()))

proc sameTarget*(
    a, b: RuntimeKeyMapping, mode: EditorMode, parser: CommandLineParser
): bool =
  ## Whether the two do the same in `mode`, however their right-hand sides are
  ## written: `save x` and `w x` are both `:w x`, unless `parser` has another
  ## command for `:w`.
  if a.kind != b.kind:
    return false
  case a.kind
  of rmkKeySequence:
    a.targetKeys == b.targetKeys and a.noremap == b.noremap
  of rmkCommand:
    let (x, y) = (a.command, b.command)
    if x.kind != y.kind:
      return false
    case x.kind
    of ctMotion:
      x.motion == y.motion
    of ctModeSwitch:
      # In Visual mode `switch-to-visual` ends it, where `mode_switch visual` stays.
      # The line and block modes also use the mappings of Visual.
      x.targetMode == y.targetMode and (
        x.name == y.name or not x.targetMode.isVisualAllMode or
        mode notin {EditorMode.Visual, x.targetMode}
      )
    of ctOverlaySwitch:
      # The name alone tells a backward search from a forward one.
      const Backward = "switch-to-search-backward"
      x.targetOverlay == y.targetOverlay and (x.name == Backward) == (
        y.name == Backward
      )
    of ctOperatorPending:
      x.name == y.name and x.operatorType == y.operatorType and x.reverse == y.reverse and
        x.targetChar == y.targetChar
    of ctAction, ctTextObject, ctOperator, ctCustom:
      if x.commandId == y.commandId and x.args == y.args:
        return true
      let ex = x.exCommand(mode, parser)
      ex.isSome and ex == y.exCommand(mode, parser)

proc registerCommandModeAliases(reg: KeyBindingRegistry) =
  ## Register Command mode command aliases (`:bd`, `:q`, `:w`, `:bnext` ...)
  ## as keymap targets. Each is dispatched at runtime via `hrExecCommand` /
  ## `nmrExecCommand`, routing through the full command-line parser so safety
  ## checks (modified-buffer guard etc.) are inherited automatically. Names
  ## that already exist as registered Commands (e.g. "save") are skipped — the
  ## pre-existing handler already covers them without arguments, and a
  ## mapping that gives arguments takes `cmdlineAliasCommand` instead.
  for alias in keyMappableCommandModeAliases:
    if reg.commandRegistry.hasKey(alias.name):
      continue
    reg.registerCommand(alias.execCmdlineCommand)

proc registerAllCommands*(reg: KeyBindingRegistry) =
  ## Register every default `Command` consumed by `setupDefaultBindings`.
  ## Must run before any `bindKey(string-form)` calls, because that overload
  ## resolves command names against `reg.commandRegistry` at bind time and
  ## silently skips unknown names. The Command-mode alias loop must run last
  ## so its skip-if-exists check sees the pre-registered handlers.
  reg.registerMotionCommands()
  reg.registerActionCommands()
  reg.registerCustomCommands()
  reg.registerModeSwitchCommands()
  reg.registerOverlaySwitchCommands()
  reg.registerOperatorPendingCommands()
  reg.registerCommandModeAliases()
