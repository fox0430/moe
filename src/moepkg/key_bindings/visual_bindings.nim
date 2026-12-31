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

## Default Visual / VisualBlock / VisualLine mode key bindings.
##
## The three modes share most bindings, so they live in `SharedVisualBindings`
## and are replayed against each mode in turn. The differences are kept
## separate:
##
## * `i` / `a` (textobject-inner / textobject-around) — Visual only
## * `v` / `V` / `C-v` (switch-to-visual*) — bound in Visual, reached from the
##   other two through the fallback
## * `A` (visual-block-append) — VisualBlock only
## * (nothing) — VisualLine has no bindings of its own
##
## C-s (lsp-selection-range) is shared across all three; the original code
## bound it via a `KeyCombo(... modifiers: {kmCtrl})` literal in each mode,
## which `parseKeyCombo("C-s")` handles identically.

import ../modes
import ./[registry, window_commands]

const SharedVisualBindings: seq[tuple[key, cmd: string]] = @[
  # Motion: the same commands as Normal mode
  ("h", "move-left"),
  ("l", "move-right"),
  ("j", "move-down"),
  ("k", "move-up"),
  ("C-j", "move-down"), # CTRL-J / <NL> = down (Vim built-in)
  ("C-n", "move-down"),
  ("C-p", "move-up"),
  ("g j", "move-down-screen-line"),
  ("g k", "move-up-screen-line"),
  ("g Down", "move-down-screen-line"),
  ("g Up", "move-up-screen-line"),
  ("0", "line-home"),
  ("^", "line-first-non-blank"),
  ("_", "linewise-first-non-blank"),
  ("$", "line-end"),
  ("|", "goto-column"),
  ("g _", "line-last-non-blank"),
  ("g g", "goto-first-line"),
  ("G", "goto-last-line"),
  ("+", "next-line-first-non-blank"),
  ("-", "previous-line-first-non-blank"),
  ("H", "viewport-high"),
  ("M", "viewport-middle"),
  ("L", "viewport-low"),
  ("C-b", "page-up"),
  ("C-u", "half-page-up"),
  ("C-d", "half-page-down"),
  ("C-f", "page-down"),
  ("C-e", "scroll-line-down"),
  ("C-y", "scroll-line-up"),
  # Scroll (z*)
  ("z t", "scroll-cursor-top"),
  ("z z", "scroll-cursor-center"),
  ("z .", "scroll-cursor-center-first-non-blank"),
  ("z Enter", "scroll-cursor-top-first-non-blank"),
  ("z C-j", "scroll-cursor-top-first-non-blank"), # z<NL>, as z<CR>
  ("z -", "scroll-cursor-bottom-first-non-blank"),
  ("z b", "scroll-cursor-bottom"),
  # Word motion
  ("w", "word-forward"),
  ("b", "word-backward"),
  ("e", "word-end"),
  ("g e", "word-end-backward"),
  ("W", "wide-word-forward"),
  ("B", "wide-word-backward"),
  ("E", "wide-word-end"),
  ("g E", "wide-word-end-backward"),
  ("S-Right", "word-forward"),
  ("S-Left", "word-backward"),
  ("C-Right", "wide-word-forward"),
  ("C-Left", "wide-word-backward"),
  # Paragraph motion
  ("}", "paragraph-forward"),
  ("{", "paragraph-backward"),
  # find / till / bracket / search
  ("f", "find-char"),
  ("F", "find-char-backward"),
  ("t", "till-char"),
  ("T", "till-char-backward"),
  (";", "repeat-find"),
  (",", "repeat-find-reverse"),
  ("%", "match-bracket"),
  ("/", "switch-to-search"),
  ("?", "switch-to-search-backward"),
  ("n", "search-next"),
  ("N", "search-prev"),
  ("*", "search-word-forward"),
  ("#", "search-word-backward"),
  ("g *", "search-word-forward-partial"),
  ("g #", "search-word-backward-partial"),
  ("C-\\ C-n", "end-command"),
  ("C-\\ C-g", "end-command"),
  ("C-l", "redraw"),
  # Edit
  ("I", "visual-to-insert"),
  ("d", "visual-delete"),
  ("x", "visual-delete"),
  ("D", "visual-delete-to-end"),
  ("X", "visual-delete-lines"),
  ("y", "visual-yank"),
  ("Y", "visual-yank-lines"),
  (">", "visual-indent"),
  ("<", "visual-dedent"),
  ("u", "visual-lowercase"),
  ("U", "visual-uppercase"),
  ("~", "visual-toggle-case"),
  ("r", "visual-replace-char"),
  ("S", "visual-surround-char"),
  ("J", "visual-joinlines"),
  ("c", "visual-change"),
  ("C", "visual-change-to-end"),
  ("R", "visual-change-lines"),
  (":", "switch-to-command"),
  ("!", "visual-filter"),
  ("o", "visual-swap-selection"),
  ("g v", "visual-reselect"),
  ("p", "visual-paste"),
  ("P", "visual-paste-before"),
  ("g p", "visual-paste-end"),
  ("g P", "visual-paste-before-end"),
  # Fold
  ("z f", "fold-create"),
  # Macro
  ("q", "macro-record"),
  ("\"", "register-select"),
  # Adjust + LSP
  ("C-a", "visual-increment-number"),
  ("C-x", "visual-decrement-number"),
  ("g C-a", "visual-increment-progressive"),
  ("g C-x", "visual-decrement-progressive"),
  ("C-s", "lsp-selection-range"),
  # Arrow keys and other navigation aliases
  ("Left", "move-left"),
  ("Right", "move-right"),
  ("Up", "move-up"),
  ("Down", "move-down"),
  ("Home", "line-home"),
  ("End", "line-end"),
  ("PageUp", "page-up"),
  ("PageDown", "page-down"),
  ("Backspace", "move-backspace"),
  ("C-h", "move-backspace"),
  ("Enter", "next-line-first-non-blank"),
]

# Bindings that only apply to character-wise Visual mode. In VisualBlock and
# VisualLine, `i` / `a` have no dedicated meaning — text objects are dispatched
# via pendingTextObject raw flow instead.
const VisualOnlyBindings: seq[tuple[key, cmd: string]] =
  @[("i", "textobject-inner"), ("a", "textobject-around")]

# Bound in character-wise Visual only: VisualBlock and VisualLine reach these
# through the fallback, so a command the user maps them to in Visual runs there too. A key
# sequence mapping is looked up by the exact mode and does not.
const VisualSwitchBindings: seq[tuple[key, cmd: string]] = @[
  ("v", "switch-to-visual"),
  ("V", "switch-to-visual-line"),
  ("C-v", "switch-to-visual-block"),
]

# Bindings that only apply to VisualBlock mode.
const VisualBlockOnlyBindings: seq[tuple[key, cmd: string]] =
  @[("A", "visual-block-append")]

proc bindVisualModes*(registry: KeyBindingRegistry) =
  ## Apply default bindings for Visual / VisualBlock / VisualLine. Must run
  ## after `registerAllCommands` because `bindKey(string-form)` resolves
  ## command names lazily.
  for mode in [EditorMode.Visual, EditorMode.VisualBlock, EditorMode.VisualLine]:
    for (key, cmd) in SharedVisualBindings:
      registry.bindKey(mode, key, cmd)
    for c in WindowSecondKeyCommands:
      for key in windowSecondKeys(c.key):
        registry.bindKey(mode, "C-w " & key, c.name)
    for (key, cmd) in tabPageBindings():
      registry.bindKey(mode, key, cmd)
  for (key, cmd) in VisualOnlyBindings & VisualSwitchBindings:
    registry.bindKey(EditorMode.Visual, key, cmd)
  for (key, cmd) in VisualBlockOnlyBindings:
    registry.bindKey(EditorMode.VisualBlock, key, cmd)
