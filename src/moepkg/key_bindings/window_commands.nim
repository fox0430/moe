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

## `C-w <key>` window commands. Kept free of imports so `help_generator` can
## build its `Ctrl-w` entries from the same table as the bindings.

const WindowSecondKeyCommands*: seq[tuple[key, name, desc, commandId: string]] = @[
  ("w", "window-next", "Move to the next window", "window.next"),
  ("p", "window-prev", "Move to the last accessed window", "window.prev"),
  ("h", "window-move-left", "Move to the window on the left", "window.move.left"),
  ("j", "window-move-down", "Move to the window below", "window.move.down"),
  ("k", "window-move-up", "Move to the window above", "window.move.up"),
  ("l", "window-move-right", "Move to the window on the right", "window.move.right"),
  ("c", "close-window", "Close current window (as :close)", "window.close"),
  ("q", "window-quit", "Quit current window (as :q)", "window.quit"),
  ("o", "window-only", "Close all other windows (as :only)", "window.only"),
  ("s", "window-split", "Split current window horizontally", "window.split"),
  ("v", "window-vsplit", "Split current window vertically", "window.vsplit"),
  ("_", "window-maximize-height", "Maximize window height", "window.maximize-height"),
  ("+", "window-increase-height", "Increase window height", "window.increase-height"),
  ("-", "window-decrease-height", "Decrease window height", "window.decrease-height"),
  (">", "window-increase-width", "Increase window width", "window.increase-width"),
  ("<", "window-decrease-width", "Decrease window width", "window.decrease-width"),
  ("=", "window-equalize", "Equalize all window sizes", "window.equalize"),
  ("x", "window-swap", "Swap window with next window", "window.swap"),
  ("T", "window-to-tab-page", "Move the window to a new tab page", "window.to.tab.page"),
  (
    "n", "window-new", "Create a new empty buffer in a horizontally split window",
    "window.new",
  ),
]
  ## Second key of a `C-w <key>` window command, the command it fires and that
  ## command's ActionCommands entry. Single source for `normal_bindings`
  ## (`C-w <key>` entries), `command_passthrough.windowSecondKeyToHandlerResult`
  ## (special-mode `C-w`) and the `Ctrl-w` help entries.

const TabPageCommands*: seq[tuple[key, name, desc, commandId: string]] = @[
  (
    "t", "tab-page-next", "Go to the next tab page, or to tab page [count]",
    "tab.page.next",
  ),
  (
    "T", "tab-page-prev", "Go to the previous tab page, or [count] to the left",
    "tab.page.prev",
  ),
  (
    "Tab", "tab-page-last-used", "Go to the tab page last gone from",
    "tab.page.last.used",
  ),
]
  ## The key after `g`, and after `C-w g`, of the commands that go to another
  ## tab page. Single source for the bindings, the special modes' `C-w g` and
  ## the help entries.

const TabPageKeys*: seq[tuple[key, name: string]] = @[
  ("C-PageDown", "tab-page-next"), ("C-PageUp", "tab-page-prev")
]
  ## The keys that go to another tab page from every mode but a Terminal job
  ## and the Debug viewer, which read them themselves.

const WindowSecondKeyAlternates*: seq[tuple[key: string, alternates: seq[string]]] = @[
  ("w", @["C-w"]),
  ("p", @["C-p"]),
  # The terminal sends Ctrl-H as Backspace.
  ("h", @["C-h", "Backspace", "Left"]),
  ("j", @["C-j", "Down"]),
  ("k", @["C-k", "Up"]),
  ("l", @["C-l", "Right"]),
  ("x", @["C-x"]),
  ("n", @["C-n"]),
  ("q", @["C-q"]),
  ("o", @["C-o"]),
  ("s", @["C-s", "S"]),
  ("v", @["C-v"]),
]
  ## Other second keys Vim runs the same window command for, so `C-w` works
  ## with Ctrl still held. Not `C-c`, which does nothing in Vim.

func windowSecondKeys*(key: string): seq[string] =
  ## `key` and its `WindowSecondKeyAlternates`.
  result = @[key]
  for a in WindowSecondKeyAlternates:
    if a.key == key:
      result.add a.alternates

func tabPageBindings*(): seq[tuple[key, cmd: string]] =
  ## The keys of Normal and the Visual modes that go to another tab page.
  for c in TabPageCommands:
    result.add ("g " & c.key, c.name)
    result.add ("C-w g " & c.key, c.name)
  for c in TabPageKeys:
    result.add (c.key, c.name)
