# Features

## Automatic backups

Automatic backups are disabled by default. To enable them, set `enable = true` in the `[AutoBackup]` table of the configuration file.

Backups are saved to `~/.cache/moe/backups` by default.

You can set an interval to execute backups.

## Crash recovery

When the editor crashes due to an unhandled exception, or, on Linux, is ended by a deadly signal (`SIGHUP`, `SIGINT`, `SIGQUIT`, `SIGTERM` - closing the terminal window or `kill` sends one), all modified (unsaved) buffers are automatically saved under `~/.cache/moe/crash_recovery/<timestamp>_<pid>/payload/`, one copy per buffer. A copy appears under its final name only once it is complete, as far as the process dying is concerned: nothing is fsynced, so a power loss or kernel panic can still leave a copy that never reached the disk in full. The session's `recovery.json` names the copies, the file each one came from and what ended the session; it is written last, so a session without one is a preserve that did not finish, and its copies are still offered.

On other systems a deadly signal ends moe at once, without preserving, and `:!` runs the command as it always did. On Linux, a signal that arrives during startup ends moe immediately without preserving anything, since there is nothing running yet to save the buffers. While the TUI is suspended for `:!` or `:man`, the command runs as its own job on the terminal: a signal to moe is passed on to it and, when moe holds the terminal, everything it started, and ends the `Press Enter` prompt, so moe gets back to the editor and preserves. A command still running a few seconds later gets `SIGHUP`, as a shell's jobs do when it exits, and then `SIGKILL`. `Ctrl-C` and `Ctrl-\` reach only the command, never moe; Ctrl-Z inside the command is not supported and the command keeps running. After Ctrl-Z on moe itself, `kill %1` preserves and ends it once moe is continued, and `bg` leaves it stopped until `fg`; if the shell exits meanwhile, moe preserves and ends. A stopped moe answers a signal only once it is continued: closing the terminal continues it via the kernel, while `kill %1` or a plain `kill <pid>` stays pending until the next `fg` - the unsaved buffers are kept either way. If moe has to end without getting back to the editor, it still restores the terminal. A signal moe inherited as ignored, as `nohup` leaves `SIGHUP`, stays ignored. moe always ends within 20 seconds of running time after the first signal (time spent stopped does not count): if it does not start saving within 10 seconds, it ends without preserving, and a save still running at 20 seconds is cut short with the copies written so far kept.

On next startup, if recovery files are found, a notification is shown in the status line.

## QuickRun

QuickRun is like vim-quickrun.

You can use ```\ + r``` in normal mode. And ```run``` or ```Q``` command in Command mode.  
Currently QuickRun supports these languages by default and runs the following command internally.

- Nim ```nim c -r filename```
- C ```gcc filename -o program && program```
- C++ ```g++ filename -o program && program```
- Rust ```rustc filename -o program && program```
- bash ```bash filename```
- sh ```sh filename```

A buffer with a file name is saved first, which makes its file if it is new, unless `saveBufferWhenQuickRun` is off. A buffer with no file name, or a new one QuickRun is not to save, runs from a copy. The copy and the C, C++ and Rust programs go in a private directory under `~/.cache/moe/quickrun` that is removed when the run ends, so QuickRun writes nothing to the current directory. The program still runs in the current directory.

To run files with a command of your own, such as another compiler or a language not listed above, add a `[[QuickRun.entries]]` table to the config. See [QuickRun table](configfile.md#quickrun-table).

## VSCode theme

moe supports VS Code themes in addition to dark, vivid, light, which are provided as standard.  
moe is searching and reflects the current VSCode theme if you already installed VSCode and you set "vscode" in the configuration file.

## Build on save

moe can build on save if you set true in BuildOnSave.enable in the configuration file.  
By default, the ```nim c filename``` command is executed.  
You can set workSpaceRoot and command to be executed in the configuration file.  
A build waits for the one running, whatever it builds: two builds at once can overwrite each other's output. Saves during a build queue one more run of the same command, however many saves there were.

## Backup manager

`:backup` lists the backups of the file. The list is a read-only buffer in Normal mode, so the Normal mode keys work there too, except for:

| Keys | Description |
|---|---|
| `Enter` | Show the diff with the backup under the cursor |
| `R` | Restore the backup under the cursor |
| `D` | Delete the backup under the cursor |
| `r` | Reload the backups |
| `q` | Close Backup Manager |

The diff with the current file is in Normal mode too. `q` and `Escape` go back to the list.
In the diff viewer, press `s` to toggle unified/side-by-side view and `w` to toggle word highlight. The default view follows `[DiffViewer]` in the configuration file.  
Both views keep the normal text color and mark added/deleted lines and changed words with background colors. The side-by-side view additionally keeps the file's syntax highlighting, except on changed words, which are drawn in the normal text color while word highlight is on.  

## General-purpose autocomplete

moe can now use simple auto-complete.  
It is possible to auto-complete a words in the currently open buffer.

To use language server suggestions instead of generic buffer words after a dot,
enable `lspOnlyAfterDot` in the `[Autocomplete]` table:

```toml
[Autocomplete]
lspOnlyAfterDot = true
```

For completion after a dot, buffer words remain available until the first
successful server response or if the request fails. The response replaces them,
even when it contains no suggestions; subsequent requests at the same position
may show the previous server results or an empty list while pending. Candidates
from the `moerc.toml` schema remain available. The server determines its
candidates; in Nim, those can include procedures usable with unified function
call syntax as well as fields and other symbols. Other completions continue to
merge buffer words and language-server results. The option defaults to `false`.

### Shell variables

In Bash and Zsh files, after a `$` or `${` that expands a variable, the popup
offers only names a variable can have: the words of the open buffers, then the
environment variables, marked `environment`. Language-server results are merged
in as elsewhere. The shell's keywords and builtins are left out there, unless
an open buffer uses one as a variable (`time=`, `$time`, `for time in`). Other
commands an open buffer names, such as `grep`, are still offered as its words.
In the body of a heredoc this works after `$` but not after `${`. In single
quotes, comments and other places where nothing is expanded, the usual words
are offered. Fish files get the usual words everywhere.

### moerc.toml completion

When the open buffer is `moerc.toml`, the popup also offers the settings moe
itself accepts: section headers (`[Standard]`, `[Lsp.Completion]`,
`[Lsp.rust.Completion]`, ...), the key
names of the section the cursor is in, and the accepted values of boolean and
enum keys. Each entry shows its type and description, so the configuration
reference is available while editing. The candidates are derived from the same
declarations the config loader uses, so they always match what moe accepts.

## Register

moe can use Vim-like registers.

### Number register
| Name | Description                                                                       |
|------|-----------------------------------------------------------------------------------|
| 0    | Yanked text                                                                       |
| 1    | Deleted text that spans lines, or that `%`, `{`, `}`, `` ` ``, `n`, `N`, `*` or `#` reached. Other deletes within a line go to the small delete register ```-``` |
| 2    | Every time ```1``` is filled, its previous contents move here                     |
| 3~9  | Similar to ```2```, the contents of the previous register are stored sequentially |

A delete into a named register (`"add`) also fills ```1``` when it spans lines, as in Vim.

### Small delete register
| Name | Description   |
|------|---------------|
| -    | Deleted text within a line, when no register or a clipboard one (`*`, `+`) was named |

### Named register

| Name | Description            |
|------|------------------------|
| a~z  | Any text can be stored. `A`~`Z` add to the register instead |

### No name register

Stores the value of the last used register. After adding to a named register with `A`~`Z`, it holds all of that register.

### Black hole register

`"_` keeps nothing: `"_dd` deletes a line without changing any register.

### Read-only registers

| Name | Description                    |
|------|--------------------------------|
| .    | The last inserted text         |
| :    | The last command line run      |
| %    | The current file name          |
| /    | The last search pattern        |

They can be put (`"%p`), read with Ctrl-R at the command line and listed with `:registers`. As in Vim, `".p` types the last inserted text again after the cursor (`".P` before it, and in Visual mode where the selection was), and a yank or a delete into one of them beeps and does nothing. A change (`"%cw`, `"%s`) beeps too, deletes nothing and still starts Insert. One that holds nothing yet is an error (`E29`, `E30`, `E32`, `E35`); in Visual mode `p` deletes the selection first. `":` is the last command line run in this session, not one from the saved history.

### Putting

Putting an empty register other than the unnamed one and the clipboard ones (`"*`, `"+`) is an error (`E353`); the unnamed one reads the system clipboard when it is empty. In Visual mode, `p` puts over the selection and stores the replaced text as a delete does, and `P` leaves the registers as they are.

## Bookmarks

moe supports line bookmarks inspired by vim-bookmarks. Bookmarks are per-buffer, displayed in the sidebar with a `♥` indicator, and persisted across sessions in `~/.local/state/moe/bookmarks.json`.

| Keys | Description |
|---|---|
| `g m m` | Toggle bookmark on current line |
| `g m n` | Jump to next bookmark |
| `g m p` | Jump to previous bookmark |
| `g m c` | Clear all bookmarks in current buffer |
| `:bookmarks` | Open Bookmark Manager |

Bookmarks automatically adjust their positions when lines are inserted or deleted. They are saved on exit and restored when files are reopened.

In the sidebar, bookmark markers take priority over git/session change indicators but are overridden by syntax error/warning markers. The bookmark marker symbol can be customized via `Standard.bookmarkMarker` in the configuration file.

### Bookmark Manager

`:bookmarks` lists all bookmarks across all open buffers. The list is a read-only buffer in Normal mode, so the Normal mode keys work there too, except for:

| Keys | Description |
|---|---|
| `Enter` | Jump to the bookmark under the cursor |
| `D` / `g m m` | Delete the bookmark under the cursor |
| `g m n` / `g m p` / `g m c` | Not available here |
| `q` / `Escape` | Close Bookmark Manager |

## FileTree

moe has a file tree sidebar that displays the directory structure alongside the editor window.

- `:filetree` - Open the fileTree sidebar and move the focus to it. If already open, it closes. Files opened from the sidebar open in the window last focused before it.
- Can also be opened automatically on startup via `[StartUp.FileTree]` in the configuration file. The focus then stays in the edit window.

The fileTree supports navigation (`j`/`k`/`gg`/`G`), expanding/collapsing directories (`Enter`/`o`/`x`), changing root (`C`/`u`), incremental search (`/`/`n`/`N`), and toggling hidden files (`.`). Hidden files are shown when the sidebar opens, as in the Filer.

See [How to use - FileTree Mode](howtouse.md#filetree-mode) for key bindings.

## Tab pages

As in Vim, a tab page is a layout of windows of its own, and only one is on the screen at a time. All of them share the buffer list, so the tab line lists the same buffers in each. With more than one tab page, the right end of the tab line shows their numbers, the current one highlighted; click a number to go to that tab page (with `mouse = true` under `[Standard]`, or after `:set mouse`).

- `:tabnew [file]` (or `:tabedit`) opens one right of the current one, and `Ctrl-w T` moves the current window to one.
- `gt`, `gT`, `:tabnext` and `:tabprevious` go to the next and the previous one, `3gt` to the third, and `g<Tab>` to the one last gone from. `Ctrl-PageDown` and `Ctrl-PageUp` do so from Insert and Replace mode too, which go on there. They work from the viewers and the FileTree sidebar as well, though the Filer, the Config window and the FileTree sidebar take no count; from a running Terminal job, use `Ctrl-w gt` and `Ctrl-w gT`.
- `:tabclose` closes one and `:tabonly` all the others. Changed buffers and running Terminal jobs stay in the buffer list. Closing the last window of a tab page closes the tab page too.
- `:tabmove` moves the current one, and `:tabs` lists them with their windows.

The FileTree sidebar belongs to the tab page it was opened in.

## Search count

After a search, the status line of the active window shows the cursor's place among the matches, as `[3/10]`: the matches that start at or before the cursor, then all of them. It follows the cursor in Normal and Visual mode and, with `incsearch`, the pattern being typed after `/` or `?`, and goes away with `:noh`, double-Escape, or a search with no match. It shows with `hlsearch` off too. A large buffer shows `[?/??]` while it is being counted.

Set `searchCount = false` in `[StatusLine]` to turn it off.

## Runtime Key Mapping

moe supports Vim-like runtime key mapping commands. You can remap keys during an editing session using Command mode commands.

- `:nmap {lhs} {rhs}` - Map keys in Normal mode
- `:imap {lhs} {rhs}` - Map keys in Insert mode
- `:vmap {lhs} {rhs}` - Map keys in Visual modes
- `:rmap {lhs} {rhs}` - Map keys in Replace mode
- `:cmap {lhs} {rhs}` - Map keys in Command mode
- `:map {lhs} {rhs}` - Map keys in all modes (except Command mode)

The `:map` family expands the right-hand side recursively, like Vim's `:map` (a right-hand side that starts with the left-hand side does not expand its first key again, so `:nmap a ab` is not recursive). The `:noremap` family (`:noremap`, `:nnoremap`, `:inoremap`, `:vnoremap`, `:cnoremap`) maps keys non-recursively (the right-hand side is replayed verbatim). Unmapping (`:unmap`) or clearing (`:mapclear`) restores the built-in default for the affected keys.

The right-hand side can be a command name, a command with arguments (`<command> <args...>`), a key sequence, a mode switch (`mode_switch <mode>`), or an overlay switch (`overlay_switch command|search|rename`). For example, `:nmap C-e mode_switch insert` makes Ctrl-E enter Insert mode. The same forms are accepted in the `[KeyMapping]` config section. One difference: in the `:map` family, a right-hand side that starts with a Vim-style `:` command name (`w`, `x`, `bd`, ..., the [aliases](configfile.md#command-mode-command-aliases) except `saveall`) is a key sequence, as in Vim, so `:nnoremap Q w` moves by a word and `:nnoremap C-s :w<CR>` runs `:w`. In `[KeyMapping]` these names run the `:` command. moe's own command names such as `save` and `undo` are commands in both.

Mappings are session-only and are not persisted across restarts. For persistent key mappings, use the `[KeyMapping]` section in `moerc.toml`, or the dedicated `keybindings.toml` file (same entry format, with the mode tables at the top level). When `moerc.toml` or `keybindings.toml` changes (`liveReloadOfConf` watches them for external changes), the key mappings are re-applied from the config — the configuration is authoritative, so removed entries take effect and any session-only `:nmap`/`:map` mappings are reset. A change to the theme file in use alone only rereads its colors. Use `[KeyMapping.All]` to apply mappings to all modes at once, `[KeyMapping.VisualAll]` for all visual modes, mode-specific sections like `[KeyMapping.Normal]`, `[KeyMapping.Visual]`, `[KeyMapping.VisualLine]`, `[KeyMapping.VisualBlock]` for individual modes, or special mode sections like `[KeyMapping.Filer]`, `[KeyMapping.Config]`, `[KeyMapping.Terminal]`, etc. `[KeyMapping.Help]`, `[KeyMapping.LogViewer]`, `[KeyMapping.BufferManager]`, `[KeyMapping.BookmarkManager]`, `[KeyMapping.BackupManager]`, `[KeyMapping.DiffViewer]`, `[KeyMapping.RecoveryManager]`, `[KeyMapping.RecentFile]`, `[KeyMapping.References]`, `[KeyMapping.DocumentSymbol]`, `[KeyMapping.CallHierarchy]` and `[KeyMapping.Debug]` apply to Normal mode in that viewer only. See [configfile.md](configfile.md#keymapping-table) and [configfile.md](configfile.md#keybindingstoml-dedicated-keymap-file).

Key notation supports regular keys (`a`, `j`), modifier keys (`C-s`, `M-x`), special keys (`Escape`, `Enter`, `Tab`, `F1`-`F12`), and multi-key sequences in both space-separated (`j j`) and Vim-style concatenated (`jj`) notation. Vim's notation (`<leader>`, `<C-w>`, `<CR>`) works on both sides: a right-hand side with a `<...>` key in it is read as Vim reads it, a space included, so `:nnoremap <leader>w :w<CR>` and `:inoremap jk <Esc>` work as in Vim, and `<Nop>` maps a key to nothing.

See [How to use - Runtime Key Mapping](howtouse.md#runtime-key-mapping) for full details.

## EditorConfig

moe supports [EditorConfig](https://editorconfig.org) for maintaining consistent coding styles across editors.

When a file is opened, moe automatically looks for `.editorconfig` files, from the file's directory with symlinks followed up to the root, and applies the settings to the buffer. It does the same for the new name when an unnamed buffer is first written with `:w filename` and on `:saveas`, so the file is written with the encoding, line endings and final newline set for it; if that write fails, the buffer keeps its former name and settings, and trailing whitespace trimmed only for the new name comes back. Indentation set with `:set` stays. EditorConfig is enabled by default and can be disabled in the configuration file.

Supported properties:

| Property | Description |
|---|---|
| `indent_style` | `space` or `tab` |
| `indent_size` | Number of columns for indentation |
| `tab_width` | Number of columns for tab character |
| `end_of_line` | `lf`, `crlf`, or `cr` |
| `charset` | `utf-8`, `utf-8-bom`, `utf-16be`, `utf-16le` |
| `trim_trailing_whitespace` | `true` or `false` (applied on save; an auto save trims nothing in a file while an Insert or Replace session is open in it, and otherwise leaves the line being typed on. With `forceInsertMode`, Insert does not hold the trim back, and the cursor line of every window showing the file is left. A space left this way is written to the file, and is trimmed by the next `:w`, or by the next auto save after another edit) |
| `insert_final_newline` | `true` or `false` |

Per-buffer overrides are automatically applied when switching between windows, so different files can have different settings simultaneously.

`:set tabstop`, `:set shiftwidth`, `:set softtabstop` and `:set expandtab` win over `.editorconfig` in the buffer they are typed in. `.editorconfig` wins over the indent recommended for the file type (`recommendedIndent` in the [Filetype table](configfile.md#filetype-table)), and that over the rest of the configuration file. `:e` or `:e!` without a file name, or a `:q!` that discards the buffer's changes, drops what `:set` gave the buffer, which goes back to `.editorconfig`, or else to the file type's indent, or else to the current default. That default is the last value given with `:set`, if any, not the one in the configuration file. A reload because another program changed the file keeps what `:set` gave the buffer.

## Buffer Backends

moe supports multiple buffer backend implementations. Each backend offers different performance characteristics suited to different editing scenarios. You can configure the default backend in `moerc.toml`.

### Auto (Default)

Automatically selects the optimal backend based on file size. Files smaller than 1 MiB use GapBuffer, and files 1 MiB or larger use PieceTable, which takes less memory for large files.

### GapBuffer

A line-oriented gap buffer. Lines are stored in a flat array with a logical gap at the current edit position. Edits near the gap are very fast; edits far from the gap require moving the gap first.

Best for small to medium files with sequential/localized edits.

| Operation | Time Complexity |
|---|---|
| Get line | O(1) |
| Insert/Delete line | O(1) amortized |
| Insert into line | O(L) (L = line length) |
| Delete range | O(k) (k = lines spanned) |
| Undo/Redo | O(operation cost) |

### SqrtDecomp

A sqrt-decomposition. Lines are partitioned into blocks whose size is kept at ≈ sqrt(n): the target block size is recomputed and the whole structure rebalanced whenever the line count doubles or halves, and blocks split (above 2×target) or merge (below target/2) per edit. There are ≈ sqrt(n) blocks of ≈ sqrt(n) lines, so locating a line scans ≈ sqrt(n) blocks. Each block also caches its content length, letting linear char-index lookups skip whole blocks.

Best for large files with scattered (random-access) edit patterns, where balanced O(sqrt(n)) access avoids the gap-movement cost of GapBuffer.

| Operation | Time Complexity |
|---|---|
| Get line | O(sqrt(n)) |
| Insert/Delete line | O(sqrt(n)) (amortized, incl. rebalance) |
| Insert into line | O(sqrt(n) + L) |
| Delete range | O(sqrt(n) * k) (k = lines spanned) |
| Find line start | O(sqrt(n)) |
| Line count / Char count | O(1) (cached) |
| Undo/Redo | O(operation cost) |

(Both the block size and the block count are kept at Θ(sqrt(n)); rebalancing on line-count doubling/halving is amortized O(1). L = line length.)

### Rope

A B-tree rope where text is stored as raw bytes in leaf nodes. Internal nodes maintain subtree byte length and newline count metadata, enabling efficient tree walks. Tree height is O(log n) for all operations.

Best for large files with arbitrary-position edits requiring consistent O(log n) performance.

| Operation | Time Complexity |
|---|---|
| Get line | O(log n + L) |
| Insert/Delete line | O(log n) |
| Insert into line | O(log n + \|text\|) |
| Delete range | O(log n) |
| Find line start | O(log n) |
| Undo/Redo | O(operation cost) |

### PieceTable

A persistent Red-Black tree of "pieces", each describing a span in a text chunk it references: the original text, or one of any number of add chunks. Only the active add chunk is appended to; a checkpoint freezes it, so the next write starts a new one, and restoring the checkpoint frees the chunks written after it that nothing else holds. The tree uses path-copying (Okasaki-style functional updates) so that old tree roots remain valid even after mutations. This enables **O(1) snapshot-based undo/redo**.

Best for any file size; particularly suited when undo/redo performance matters.

| Operation | Time Complexity |
|---|---|
| Get line | O(log P + L) |
| Insert/Delete line | O(log P) |
| Insert into line | O(log P) |
| Delete range | O(K log P) |
| Find line start | O(log P) |
| Take snapshot | **O(1)** |
| Restore snapshot (Undo/Redo) | **O(1)** |

(P = number of pieces in the tree. Coalescing keeps P bounded in practice.)

### Undo/Redo

- **GapBuffer, SqrtDecomp, Rope**: Operation-based undo/redo. Each edit records its inverse operation (e.g., insert ↔ delete). Undo replays the inverse; redo replays the original.
- **PieceTable**: Snapshot-based undo/redo. Before each edit, an O(1) snapshot of the tree root is captured. Undo/redo simply swaps the current root with the saved snapshot. Transactions (multi-operation edits) are also covered by a single snapshot.

### Comparison Summary

| Feature | GapBuffer | SqrtDecomp | Rope | PieceTable |
|---|---|---|---|---|
| Line access | **O(1)** | O(sqrt n) | O(log n) | O(log P) |
| Line insert/delete | O(1) amort | O(sqrt n) amort | O(log n) | O(log P) |
| Char count | O(n) | **O(1)** | **O(1)** | **O(1)** |
| Find line start | O(n) | O(sqrt n) | O(log n) | O(log P) |
| Undo/Redo | O(op) | O(op) | O(op) | **O(1)** |
| Structure | Mutable array | Mutable blocks | Mutable B-tree | Persistent RB-tree |
| Ideal file size | Small–Medium | Large | Large | Any |

## Terminal mode

moe has a built-in terminal emulator. You can run a shell or any command inside the editor window.

- `:terminal` - Open an interactive shell (default shell)
- `:terminal command` - Run a specific command (e.g. `:terminal ls -la`)
- `:tgterm` - Show the terminal this window showed last, else the one last shown in any window, or a new shell when there is none. From a terminal, go back to what the window showed before its terminals, or to a new empty buffer when only terminals are open; the cursor and the scroll position come back as they were left. A window that showed no file of its own, such as a split a terminal was opened in at once, goes to the file it was split from, else to the one last shown in any window
- `:terms` (or `:picker terms`) - Pick from the terminals, the last shown first but the window's own last
- `:termnext`, `:termprevious` - Show the next or the previous terminal, by buffer number

Since a terminal takes the keys typed in it, map `tgterm` in both modes to switch back and forth with one key:

```toml
[KeyMapping.Normal]
"C-t" = "tgterm"

[KeyMapping.Terminal]
"C-t" = "tgterm"
```

Terminal mode has two sub-modes:

- **Terminal-Input**: All keystrokes are forwarded to the running shell/command. Press `Ctrl-\ Ctrl-n` to switch to Terminal-Normal sub-mode. A `Ctrl-\` followed by any other key is forwarded to the shell ahead of that key, including the `Ctrl-W` window commands the editor handles itself - the quit character is always spent on the very next keystroke. `Ctrl-\ Ctrl-\` sends one quit character (`SIGQUIT`) to the running program.
- **Terminal-Normal**: Browse a read-only copy of the terminal output in its colors, without line numbers. It is Normal mode: moving, searching, Visual, yanking, macros and Normal mode mappings work on it. `i`, `a`, `I` and `A`, also in Visual, return to Terminal-Input sub-mode; the edits are refused. Terminal-Normal belongs to the session, as in Vim: every window showing it, or coming to it later, browses the same copy, and going back to Terminal-Input in one window takes them all back. After the program has exited, `q` closes its tab and, as `:bd` does, the windows showing it but the last.

The status line shows the name of the terminal, such as `[Terminal: bash (1)]`, to tell sessions apart. It stands where an unnamed buffer shows `[No Name]`, so, like that, it is shown whatever `filename` and `directory` in `[StatusLine]` say.

When a command finishes (e.g. `:terminal ls`), an interactive shell takes over in the same terminal, so the output stays on screen. When the shell exits, its tab closes, whether a window shows it or not, as in Vim, and so do the windows showing it, as with `:bd`. A session in Terminal-Normal keeps its tab while a window shows it, until `q` closes it or no window does.

While a terminal program is still running, the editor refuses to quit, as quitting would end it: `:q`, `:wq`, `:x` and `ZZ` on the last window, `:qa` and `:restart` show the program instead, and `:wqa` reports it. `:wq`, `:x`, `ZZ` and `:wqa` still write the files first. On a window showing a running program, `:wq`, `:x` and `ZZ`, with or without `!`, are refused before any write, as Vim cannot write it; `:wq {file}` writes the output there, then closes the window as `:q` does. `:q!` closes the window and ends it, unless another window shows it too; `:bd!` ends it then. On the last window, `:q!` and `ZQ` end the program the window shows, but are refused for any other. `:qa!`, `:wqa!`, `:cq` and `:restart!` end every program and quit. Likewise, `:bd` and the buffer manager refuse to delete a terminal whose program is still running; `:bd!` ends it.
