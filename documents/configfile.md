# Configuration file

Write moe's configuration file in toml.  
The file is searched in the following locations (in order):

1. `$XDG_CONFIG_HOME/moe/moerc.toml` (`%APPDATA%\moe\moerc.toml` on Windows)
2. `~/.config/moe/moerc.toml`

An empty or relative `$XDG_CONFIG_HOME` is ignored, here and for the other
files moe looks up in these directories.

You can use the [example](../example/moerc.toml).

## Configuration Items

### CursorType

- type: string

| Name |
|:-----------------------------|
| terminalDefault |
| blinkBlock |
| blinkIbeam |
| nonBlinkBlock |
| nonBlinkIbeam |


### ColorMode

- type: string

| Name | Description |
|:-----------------------------|:-----------------------------|
| none | No colors |
| 8 | 8 colors |
| 16 | 16 colors |
| 256 | 256 colors |
| 24bit | 24-bit color, or as many colors as the terminal has (default) |

A mode with more colors than the terminal has is lowered to what it has. Whether
it has 24-bit color is told from `COLORTERM` (`truecolor` or `24bit`), a `TERM`
ending in `-direct`, or terminfo.


### ClipboardTool

- type: string

| Name |
|:-----------------------------|
| xsel |
| xclip |
| wl-clipboard |
| win32yank |
| pbcopy |


### StatusLineItem

- type: string

| Name | Description |
|:-----------------------------|:-----------------------------|
| `{lineNumber}` | Current line number (1-indexed) |
| `{totalLines}` | Total lines in buffer |
| `{columnNumber}` | Current column number (1-indexed) |
| `{totalColumns}` | Total columns in current line |
| `{encoding}` | File encoding (e.g., UTF-8) |
| `{lineEnding}` | Line ending (LF, CRLF, CR, or RAW for undecoded bytes) |
| `{fileType}` | File type/language (e.g., Nim, Toml) |
| `{fileTypeIcon}` | Not implemented yet: shown as is |
| `{percentage}` | Line percentage (e.g., 50%) |
| `{mode}` | Current editor mode |
| `{filename}` | Last component of the file name, as Vim's %t |
| `{directory}` | Directory of the full name, as Vim's %:p:h, with the home shown as `~` |
| `{filePath}` | File name as Vim's %f, with the home shown as `~` |
| `{fullPath}` | Full name as Vim's %F, with the home shown as `~`. Not the `[StatusLine] fullPath` setting |
| `{gitBranch}` | Git branch name |
| `{gitChanges}` | Git changes (+N ~N -N) |
| `{<}` | Where the text is cut when too wide, as Vim's %<; shows nothing |

`{filename}`, `{filePath}` and `{fullPath}` show a buffer as the file name left of the ruler does: a terminal's name, `[No Name]` without a file (nothing in special modes), and a directory in the Filer with a trailing `/`. A name keeps its own blanks at either end of the text.


### BufferBackend

- type: string

| Name | Description |
|:-----------------------------|:-----------------------------|
| auto | Pick a backend based on the file size (default) |
| gapBuffer | GapBuffer |
| sqrtDecomp | Sqrt Decomposition |
| rope | Rope (B-tree) |
| pieceTable | Piece Table (Red-Black Tree) |


### ThemeKind

- type: string

| Name | Description |
|:-----------------------------|:-----------------------------|
| default | The default theme (`example/themes/one_dark.toml`) |
| vscode | VSCode theme |
| config | User theme. Also please set `Theme.path` |

### Filetype

- type: string

The names accepted by `filetype` in `[[QuickRun.entries]]` and
`[[Hook.entries]]`. Any of `Name`, `Display name` and `Aliases` works,
ignoring case and `_`. `${filetype}` expands to `Name`.

<!-- AUTO-GEN:start FiletypeNames -->
| Name | Display name | Aliases |
|:---|:---|:---|
| astro | Astro |  |
| bash | Bash | sh |
| c | C |  |
| commiteditmsg | COMMIT_EDITMSG |  |
| cpp | C++ | cxx |
| csharp | C# | cs |
| css | CSS |  |
| diff | Diff |  |
| dockerfile | Dockerfile | docker |
| fish | Fish |  |
| gitignore | gitignore |  |
| gitrebasetodo | git-rebase-todo |  |
| go | Go | golang |
| haskell | Haskell | hs |
| html | HTML |  |
| hyprland | Hyprland | hyprlang |
| java | Java |  |
| javascript | JavaScript | js |
| json | Json |  |
| jsonc | Jsonc |  |
| jsx | JavaScriptReact |  |
| latex | LaTeX | tex |
| lisp | Lisp |  |
| log | Log |  |
| lua | Lua | luau |
| markdown | Markdown | md |
| nim | Nim |  |
| python | Python | py |
| rust | Rust | rs |
| scss | SCSS |  |
| tcl | Tcl |  |
| toml | Toml |  |
| tsx | TypeScriptReact |  |
| typescript | TypeScript | ts |
| vim | Vimscript | viml, vim9 |
| xml | XML |  |
| yaml | Yaml | yml |
| zsh | Zsh |  |
<!-- AUTO-GEN:end FiletypeNames -->

### Standard table

<!-- AUTO-GEN:start Standard -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| number | bool | true | Display line numbers |
| relativeNumber | bool | false | Display relative line numbers |
| statusLine | bool | true | Display status lines |
| syntax | bool | true | Enable syntax highlighting |
| indentationLines | bool | true | Enable indentation lines, one at the start of each full indent width from the first column (none in listings, command output or when the width is 1) |
| tabStop | integer | 2 | Tab width |
| shiftWidth | integer | 0 | Indent width (0 = use tabStop). `recommendedIndent` in `[Filetype]` wins over it |
| softTabStop | integer | 0 | Tab/Backspace width in insert mode (0 = use tabStop). `recommendedIndent` in `[Filetype]` wins over it |
| expandTab | bool | false | Expand tabs to spaces. `recommendedIndent` in `[Filetype]` wins over it |
| foldMethod | string (enum: manual, indent) | manual | How folds are made in a new buffer: "manual" (zf) or "indent" (from the indent of the lines) |
| foldEnable | bool | true | Show folds closed in a new buffer; false opens every fold (Vim's 'nofoldenable') |
| splitRight | bool | false | Open a vertical split right of the current window (Vim's 'splitright') |
| splitBelow | bool | false | Open a horizontal split below the current window (Vim's 'splitbelow') |
| sidebar | bool | true | Enable Sidebars for editor views |
| scrollbar | bool | false | Enable scrollbar on the right edge of windows |
| scrollbarWidth | integer | 1 | Scrollbar width in characters (0 = hidden) |
| bookmarkMarker | string | "♥ " | Bookmark indicator symbol in sidebars |
| showModifiedLines | bool | true | Show modified/inserted line indicators in sidebars |
| autoCloseParen | bool | true | Automatic closing brackets and quotes. Typing a closing character before the same one steps over it. After a backslash that is not itself escaped a bracket or quote goes in as typed, as does a single quote after a word character, except in Python after a whole string prefix such as f or rb |
| autoIndent | bool | true | Automatic indentation |
| smartIndent | bool | false | Language-aware indent on Enter, o, O and a typed closer: by brackets in code languages, plus the one statement a control statement takes without braces (`if (x)`, then `foo();`) in C, C++, C#, Java, JavaScript and TypeScript, where a typed `else` goes to its `if`, a typed `catch` or `finally` to its `try` and a typed `{` to its control statement, block words (if/then/fi, do/done, case/esac) in Bash and Zsh and (if/then/end, do/end, function/end, repeat/until) in Lua, a trailing `:` in Python and YAML, and var/let/const/type, trailing or/and/object/tuple/enum and trailing `:` or `=` in Nim |
| ignorecase | bool | true | Enable ignorecase when searching |
| smartcase | bool | true | Enable smartcase when searching |
| forceInsertMode | bool | false | Keep editable buffers in Insert mode; Ctrl-O opens the command line |
| disableChangeCursor | bool | false | Disable change of the cursor shape |
| defaultCursor | string (enum: terminalDefault, blinkBlock, blinkIbeam, nonBlinkBlock, nonBlinkIbeam) | terminalDefault | The cursor shape of the terminal emulator you are using |
| normalModeCursor | string (enum: terminalDefault, blinkBlock, blinkIbeam, nonBlinkBlock, nonBlinkIbeam) | blinkBlock | The cursor shape in Normal mode |
| insertModeCursor | string (enum: terminalDefault, blinkBlock, blinkIbeam, nonBlinkBlock, nonBlinkIbeam) | blinkIbeam | The cursor shape in insert mode |
| liveReloadOfConf | bool | false | Enable live reload of the configuration: moerc.toml, keybindings.toml, the theme file in use (kind = config) and the Matter grammars are watched. A file saved or touched without changing its content is not reloaded. A file that fails to load is reported and its last loaded content stays in use, as it does while a file is missing or empty for a moment. While moerc.toml or the theme file in use is missing or empty, the last one loaded stays in use; a missing keybindings.toml or Matter grammar is dropped. Relative paths in moerc.toml settings kept this way (the theme file, Matter grammars) are taken from the directory of the moerc.toml found now, such as a new one earlier in the search order, as the next start does |
| incrementalSearch | bool | true | Enable incremental search |
| popupWindowInExmode | bool | true | Show Pop-up window in Command mode |
| autoDeleteParen | bool | true | Delete adjacent matching brackets or quotes together: Backspace in Insert mode or X between them, or x on the first one (x and X only with a count of 1) |
| liveReloadOfFile | bool | true | Enable live reload of opening files. A reload is one undoable edit while it fits the reload limits; past them the buffer is replaced and the undo history is cleared |
| colorMode | string (enum: 8, 16, 256, 24bit, none) | 24bit | Maximum number of colors to use. Lowered to what the terminal supports, as detected from `TERM`, `COLORTERM` and terminfo, but never below 8 unless set to `none`. A `TERM` without colors wins over `COLORTERM`, giving 8. `NO_COLOR` is ignored. The default theme is then drawn in colors made for that many |
| mouse | bool | false | Enable the mouse: click to move the cursor, drag or double-click to select |
| mouseScrollMovesCursor | bool | true | Take the cursor along when the mouse wheel scrolls a window, so it stays in view. When false, the cursor stays where it was |
| lineWrap | bool | true | Enable line wrapping |
| timeoutlen | integer | 1000 | Key mapping timeout in milliseconds (0 = no timeout) |
| leader | string | "\\\\" | Keys `<leader>` stands for in a key mapping (`"Space"`, `","`); empty is the default, as in Vim |
| bracketSplit | string (enum: disable, noIndent, indent) | disable | Behavior when pressing Enter between matching bracket pairs (disable/noIndent/indent) |
<!-- AUTO-GEN:end Standard -->


### BufferBackend table

<!-- AUTO-GEN:start BufferBackend -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| kind | string (enum: auto, gapBuffer, sqrtDecomp, rope, pieceTable) | auto | Buffer data structure. "auto" selects backend based on file size |
<!-- AUTO-GEN:end BufferBackend -->


### Clipboard table

<!-- AUTO-GEN:start Clipboard -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable system clipboard |
| tool | string (enum: xsel, xclip, wl-clipboard, win32yank, pbcopy) | xsel | The clipboard tool for Linux |
<!-- AUTO-GEN:end Clipboard -->


### TabLine table

<!-- AUTO-GEN:start TabLine -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable tab line |
<!-- AUTO-GEN:end TabLine -->


### StatusLine table

<!-- AUTO-GEN:start StatusLine -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| multipleStatusLine | bool | true | Show multiple status lines |
| mode | bool | true | Display the current mode |
| filename | bool | true | Display the filename |
| changedMark | bool | true | Display the buffer changed mark |
| directory | bool | true | Display the file path as Vim's %f: as opened, but relative to the current directory when the file is under it for a full path given at startup and for every name after a `:cd`; false shows the filename only (unless fullPath is set) |
| fullPath | bool | false | Display the file path in full as Vim's %F, with the home shown as `~`; takes precedence over directory and filename |
| gitChangedLines | bool | true | Display number of changed lines |
| gitBranchName | bool | true | Display the current git branch name |
| showGitInactive | bool | false | Display the git branch name on the status line in inactive windows |
| showModeInactive | bool | false | Display the mode on the status line in inactive windows |
| searchCount | bool | true | Display the cursor's place among the search matches |
| setupText | string | "{lineNumber}/{totalLines} {columnNumber}/{totalColumns} {<}{encoding} {lineEnding} {fileType}" | Text to customize the items displayed in the status line. Please check StatusLineItem. When too wide, it loses its start, or with `{<}`, what follows it, with `<` marking the cut, as Vim's %<. When what precedes `{<}` does not fit, it loses its end, with `>`. The former default, without `{<}`, is read as the current one |
<!-- AUTO-GEN:end StatusLine -->


### BuildOnSave table

<!-- AUTO-GEN:start BuildOnSave -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | false | Enable build on save |
| workspaceRoot | string (optional) | none | Project root directory |
| command | string (optional) | none | Override commands executed at build |
| timeout | integer | 300 | Build timeout (seconds, 0 = no timeout) |
<!-- AUTO-GEN:end BuildOnSave -->


### Highlight table

<!-- AUTO-GEN:start Highlight -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| backend | string (enum: builtin, matter) | builtin | Syntax highlighting backend (builtin or matter) |
| matterGrammarFiles | string array | [] | TextMate grammar files, resolved inside Moe's configuration directory |
| currentLine | bool | true | Highlight the current line background, except in Visual mode |
| currentColumn | bool | false | Highlight the current column background |
| reservedWord | string array | ["TODO", "WIP", "NOTE"] | Highlight any words |
| replaceText | bool | true | Highlight replacement text |
| pairOfParen | bool | true | Highlight a pair of brackets |
| fullWidthSpace | bool | true | Highlight full-width spaces |
| trailingSpaces | bool | true | Highlight trailing spaces |
| currentWord | bool | true | Highlight other uses of the current word under the cursor |
| findCharHighlight | bool | true | Highlight f/F/t/T matches |
| colorCodeHighlight | bool | true | Highlight inline color codes (#RRGGBB, #RGB) with their actual color |
| gitConflict | bool | true | Highlight git merge conflict blocks (`<<<<<<<` / `=======` / `>>>>>>>`) |
| gitConflictTwoColor | bool | true | Use GitHub-style two-color scheme (ours / theirs distinct); false for single red background |
| uri | bool | true | Underline URIs |
| yank | bool | false | Highlight yanked text for a moment |
| yankTimeout | integer | 150 | How long yanked text stays highlighted (milliseconds) |
| maxHighlightLineLength | integer | 3000 | Stop syntax highlighting a line past this many characters (0 = unlimited). A line of up to 256 KiB is still read to its end, without coloring the rest, so that the lines below it get the right colors |
<!-- AUTO-GEN:end Highlight -->


### AutoBackup table

<!-- AUTO-GEN:start AutoBackup -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | false | Enable automatic backups |
| backupDir | string (optional) | "~/.cache/moe/backups" | Directory to save backup files |
| idleTime | integer | 10 | Start backup when there is no operation times (seconds) |
| interval | integer | 5 | Backup interval (minutes) |
| dirToExclude | string array | ["/etc"] | Exclude dirs for where you don't want to produce automatic backups. A file is excluded when its path with directory symlinks followed lies under one. An entry through a symlinked directory also excludes where it leads. A leading ~ is the home directory; a relative entry excludes nothing |
<!-- AUTO-GEN:end AutoBackup -->


### QuickRun table

QuickRun runs the current buffer with a command it picks from the buffer's
file type: `nim c -r` for Nim, `gcc` for C, and so on (see
[features](features.md#quickrun)). Each `[[QuickRun.entries]]` table names a
command of your own, and the files it is for.

```toml
[QuickRun]
saveBufferWhenQuickRun = true

# Run Nim files as scripts.
[[QuickRun.entries]]
filetype = ["nim"]
command = "nimbang ${file}"

# Python files under a scratch directory, picked by path.
[[QuickRun.entries]]
filter = "/scratch/.*\\.py$"
command = "uv run ${file}"
```

- The entries are tried in the order they are written, and the first that
  matches runs. A buffer no entry matches runs the built-in command. An entry
  with neither `filetype` nor `filter` matches every buffer, so put it last.
- `filetype`, `filter`, the placeholders (`${file}`, `${dir}`, ...) and the
  way `command` is split into arguments are those of
  [`[[Hook.entries]]`](#hook-table). The command is not run through a shell.
- `${file}` is the absolute path of the file that runs. A buffer with a file
  name runs from that file, saved first and made if it is new, unless
  `saveBufferWhenQuickRun` is off. A buffer with no file name, or a new one
  QuickRun is not to save, runs from a copy in QuickRun's private directory,
  which is then `${dir}`. The copy takes the buffer's file name, so
  `${basename}` is the buffer's; with no file name it is `quickruntemp`, with
  the built-in extension for its file type when there is one.
- A buffer with no file name matches no entry with a `filter`.
- The command runs in the file's directory unless `workingDir` says otherwise;
  a relative `workingDir` is taken from the file's directory. One that runs
  from a copy takes both from moe's current directory instead (the one `:cd`
  sets), where the built-in commands run.
- `timeout` and `saveBufferWhenQuickRun` apply to entries as to the built-in
  commands. The other keys of `[QuickRun]` belong to the built-in commands
  only. `nimAdvancedCommand`, `NimOptions`, `shOptions` and `bashOptions` are
  split into arguments as `command` is, so `NimOptions = "-d:release
  --opt:speed"` passes two options, and a quote left open in one is reported
  at startup; `ClangOptions` and `CppOptions` go into the shell line that
  compiles. A value that once went whole as one argument needs quotes now:
  `NimOptions = "--passC:'-O2 -march=native'"`.

<!-- AUTO-GEN:start QuickRun -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| saveBufferWhenQuickRun | bool | true | Save buffer when run QuickRun |
| timeout | integer | 30 | Command timeout (seconds, 0 = no timeout) |
| nimAdvancedCommand | string (optional) | none | Nim compiler advanced args |
| clangOptions | string (optional) | none | C lang compiler options. The default compiler is gcc |
| cppOptions | string (optional) | none | C++ compiler options. The default compiler is gcc |
| nimOptions | string (optional) | none | Nim compiler options |
| shOptions | string (optional) | none | sh options |
| bashOptions | string (optional) | none | bash options |
<!-- AUTO-GEN:end QuickRun -->

`command` is required; an entry without one is reported and dropped whole.
Keys of a `[[QuickRun.entries]]` table:

<!-- AUTO-GEN:start QuickRun.entries -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| command | string |  | Command line to run |
| filetype | string array | [] | File types this applies to, named as in Filetype (default: every type) |
| filter | string |  | Regex the file path must match (default: every path) |
| workingDir | string |  | Directory to run the command in (default: the file's) |
<!-- AUTO-GEN:end QuickRun.entries -->


### Notification table

<!-- AUTO-GEN:start Notification -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| screenNotifications | bool | true | Show all messages/notifications in the command line |
| logNotifications | bool | true | Record all messages/notifications to the log |
| autoBackupScreenNotify | bool | true | Auto backups messages/notifications in the command line |
| autoBackupLogNotify | bool | true | Auto backups messages/notifications to the log |
| autoSaveScreenNotify | bool | true | Auto save messages/notifications in the command line |
| autoSaveLogNotify | bool | true | Auto save messages/notifications to the log |
| yankScreenNotify | bool | true | Yank messages/notifications in the command line |
| yankLogNotify | bool | true | Yank messages/notifications to the log |
| deleteScreenNotify | bool | true | Delete buffer messages/notifications in the command line |
| deleteLogNotify | bool | true | Delete buffer messages/notifications to the log |
| saveScreenNotify | bool | true | Save messages/notifications in the command line |
| saveLogNotify | bool | true | Save messages/notifications to the log |
| quickRunScreenNotify | bool | true | QuickRun messages/notifications in the command line |
| quickRunLogNotify | bool | true | QuickRun messages/notifications to the log |
| buildOnSaveScreenNotify | bool | true | Build on save messages/notifications in the command line |
| buildOnSaveLogNotify | bool | true | Build on save messages/notifications to the log |
| filerScreenNotify | bool | true | Filer messages/notifications in the command line |
| filerLogNotify | bool | true | Filer messages/notifications to the log |
| restoreScreenNotify | bool | true | Restore messages/notifications in the command line |
| restoreLogNotify | bool | true | Restore messages/notifications to the log |
| lspScreenNotify | bool | true | Lsp messages/notifications in the command line |
| lspLogNotify | bool | true | Lsp messages/notifications to the log |
| lspForcePopup | bool | true | Force all LSP messages (including logs) to popup notifications |
| popupNotifications | bool | false | Show notifications as floating popups instead of the command line |
| popupPosition | string (enum: bottomRight, topRight, topLeft, bottomLeft) | "bottomRight" | Popup position: "topRight", "topLeft", "bottomRight", "bottomLeft" |
| popupTimeoutMs | integer | 3000 | Auto-dismiss timeout in milliseconds (minimum: 100) |
| popupMaxVisible | integer | 3 | Maximum number of simultaneous popup notifications (minimum: 1) |
| popupMaxHeight | integer or "1%"-"100%" | 0 | Maximum height of a popup: a number of rows, or a share of the height of moe such as "50%" (0 = what the screen has room for, a report of several messages getting 8 rows at most). The border is not counted |
| popupMinWidth | integer or "1%"-"100%" | 0 | Minimum width of a popup: a number of columns, or a share of the width of moe such as "50%" (0 = as wide as the message). The border or margin is counted, as in `popupMaxWidth`, which takes precedence |
| popupMaxWidth | integer or "1%"-"100%" | 60 | Maximum width of a popup: a number of columns (minimum: 10), or a share of the width of moe such as "50%". The border or margin is counted. A share of less than 10 columns counts as 10 |
| popupBorder | bool | false | Show border around popup notifications |
<!-- AUTO-GEN:end Notification -->


### Filer table

<!-- AUTO-GEN:start Filer -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| showIcons | bool | true | Show/Hidden file type icons |
<!-- AUTO-GEN:end Filer -->


### Autocomplete table

<!-- AUTO-GEN:start Autocomplete -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable/Disable General-purpose autocompletion |
| windowBorder | bool | true | Show borderline on completion window |
| lspOnlyAfterDot | bool | false | Use LSP results instead of buffer words after a dot |
| windowMaxHeight | integer or "1%"-"100%" | 0 | Maximum height of the completion windows, in Insert and Command mode: a number of rows, or a share of the height of moe such as "50%" (0 = `maxHeight` of `[PopupWindow]`, or 10 rows when that is 0 too). The border is not counted, and the window never grows past the room on the screen |
| windowMinWidth | integer or "1%"-"100%" | 0 | Minimum width of the completion windows, in Insert and Command mode: a number of columns, or a share of the width of moe such as "50%" (0 = `minWidth` of `[PopupWindow]`, or 15 columns, 20 in Command mode, when that is 0 too). The border is not counted. Set it to the same value as `windowMaxWidth` for a fixed width |
| windowMaxWidth | integer or "1%"-"100%" | 0 | Maximum width of the completion windows, in Insert and Command mode: a number of columns, or a share of the width of moe such as "50%" (0 = `maxWidth` of `[PopupWindow]`; when that is 0 too, 80 columns, or 60 in Command mode, or the minimum width when that is wider, and the details in Insert mode get 30 columns at most when the window is sized). It takes precedence over the minimum width. The border is not counted, and the window never grows past the screen |
| docWindowMaxHeight | integer or "1%"-"100%" | 0 | Maximum height of the documentation window next to the completion window: a number of rows, or a share of the height of moe such as "50%" (0 = `maxHeight` of `[PopupWindow]`, or 10 rows). The border is not counted |
| docWindowMinWidth | integer or "1%"-"100%" | 0 | Minimum width of the documentation window: a number of columns, or a share of the width of moe such as "50%" (0 = `minWidth` of `[PopupWindow]`, or 20 columns). The border is not counted. The window gets narrower where the screen has no room for it |
| docWindowMaxWidth | integer or "1%"-"100%" | 0 | Maximum width of the documentation window: a number of columns, or a share of the width of moe such as "50%" (0 = `maxWidth` of `[PopupWindow]`, or 60 columns). The border is not counted |
<!-- AUTO-GEN:end Autocomplete -->


### PopupWindow table

The sizes shared by the popup windows. A window's own setting, such as
`windowMaxHeight` of `[Lsp.Hover]`, wins over them when it is not 0.

<!-- AUTO-GEN:start PopupWindow -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| maxHeight | integer or "1%"-"100%" | 0 | Maximum height of the popup windows: a number of rows, or a share of the height of moe such as "50%" (0 = the default of each window). The border is not counted. It applies to the completion, documentation, hover and Code Lens windows and the list of values in Config mode, each unless its own setting is given. The picker and the notifications have only their own settings |
| minWidth | integer or "1%"-"100%" | 0 | Minimum width of the popup windows, signature help included: a number of columns, or a share of the width of moe such as "50%" (0 = the default of each window). The border is not counted |
| maxWidth | integer or "1%"-"100%" | 0 | Maximum width of the popup windows, signature help included: a number of columns, or a share of the width of moe such as "50%" (0 = the default of each window). It takes precedence over `minWidth`, but a window's own minimum width raises it for that window. The border is not counted |
<!-- AUTO-GEN:end PopupWindow -->


### AutoSave table

<!-- AUTO-GEN:start AutoSave -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Auto save |
| interval | integer | 5 | Auto save interval (minutes) |
<!-- AUTO-GEN:end AutoSave -->


### Persist table

<!-- AUTO-GEN:start Persist -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| commandHistory | bool | true | Saving Command mode command history |
| commandHistoryLimit | integer | 1000 | The maximum entries of Command mode command history to save |
| search | bool | true | Saving search history and the last search pattern |
| searchHistoryLimit | integer | 1000 | The maximum entries of search history to save |
| cursorPosition | bool | true | Saving last cursor position |
| bookmarks | bool | true | Saving bookmarks |
| undoFile | bool | false | Keep the undo history of a file for the next session, in an undo file written when the file is saved and read when it is opened (Vim's 'undofile'). It is not used once the file was changed elsewhere, unless moe had the file open and took the change in as one that can be undone, which it does not for a large file or with `liveReloadOfFile` of `[Standard]` off. Format on save with a BufWritePre hook: what a BufWritePost one changes after `:wq`, or after `:w` with `:q` right behind it, counts as changed elsewhere. The undo file holds deleted text too, and moe never removes it: with the option off or the file deleted, it stays in `undoDir` |
| undoDir | string |  | Directory undo files go in, made if missing; a relative one is taken from the directory of moerc.toml, empty for $XDG_STATE_HOME/moe/undo (~/.local/state/moe/undo) |
| undoFileMaxEntries | integer | 1000 | Most undo entries an undo file keeps, those nearest the text first (0 = no limit) |
| undoFileMaxBytes | integer | 33554432 | Most bytes the entries of an undo file take, those nearest the text first (0 = 1 GiB, the highest limit) |
<!-- AUTO-GEN:end Persist -->


### Log table

<!-- AUTO-GEN:start Log -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| clearOnStart | bool | false | Clear existing log file when starting with debug mode |
<!-- AUTO-GEN:end Log -->


### Debug.WindowNode table

<!-- AUTO-GEN:start Debug.WindowNode -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | All WindowNode info |
| currentWindow | bool | true | Whether the current window or not |
| index | bool | true | WindowNode.index |
| windowIndex | bool | true | WindowNode.windowIndex |
| bufferIndex | bool | true | WindowNode.bufferIndex |
| parentIndex | bool | true | Parent node's WindowNode.index |
| childLen | bool | true | WindowNode.child.len |
| splitType | bool | true | WindowNode.splitType |
| haveCursesWin | bool | true | Whether windowNode have cursesWindow or not |
| y | bool | true | WindowNode.y |
| x | bool | true | WindowNode.x |
| h | bool | true | WindowNode.h |
| w | bool | true | WindowNode.w |
| currentLine | bool | true | WindowNode.currentLine |
| currentColumn | bool | true | WindowNode.currentColumn |
| expandedColumn | bool | true | WindowNode.expandedColumn |
| cursor | bool | true | WindowNode.cursor |
<!-- AUTO-GEN:end Debug.WindowNode -->


### Debug.EditorView table

<!-- AUTO-GEN:start Debug.EditorView -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | All Editorview info |
| widthOfLineNum | bool | true | Editorview.widthOfLineNum |
| height | bool | true | Editorview.height |
| width | bool | true | Editorview.width |
| originalLine | bool | false | Editorview.originalLine |
| start | bool | false | Editorview.start |
| length | bool | false | Editorview.length |
<!-- AUTO-GEN:end Debug.EditorView -->


### Debug.BufferStatus table

<!-- AUTO-GEN:start Debug.BufferStatus -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | All BufStatus info |
| bufferIndex | bool | true | The index of BufStatus |
| path | bool | true | BufStatus.path |
| openDir | bool | true | BufStatus.openDir |
| currentMode | bool | true | BufStatus.mode |
| prevMode | bool | true | BufStatus.prevMode |
| language | bool | true | BufStatus.language |
| encoding | bool | true | BufStatus.characterEncoding |
| countChange | bool | true | BufStatus.countChange |
| cmdLoop | bool | true | BufStatus.cmdLoop |
| lastSaveTime | bool | true | BufStatus.lastSaveTime |
| bufferLen | bool | true | BufStatus.buffer.len |
<!-- AUTO-GEN:end Debug.BufferStatus -->


### Debug.Search table

<!-- AUTO-GEN:start Debug.Search -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Search debug info |
<!-- AUTO-GEN:end Debug.Search -->


### Debug.MacroState table

<!-- AUTO-GEN:start Debug.MacroState -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Macro state debug info |
<!-- AUTO-GEN:end Debug.MacroState -->


### Debug.Visual table

<!-- AUTO-GEN:start Debug.Visual -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Visual selection debug info |
<!-- AUTO-GEN:end Debug.Visual -->


### Debug.JumpList table

<!-- AUTO-GEN:start Debug.JumpList -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Jump list debug info |
<!-- AUTO-GEN:end Debug.JumpList -->


### Debug.Lsp table

<!-- AUTO-GEN:start Debug.Lsp -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | LSP debug info |
<!-- AUTO-GEN:end Debug.Lsp -->


### Git table

<!-- AUTO-GEN:start Git -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| showChangedLine | bool | true | Line changes on sidebars |
| updateInterval | integer | 1000 | Interval for updating Git information. (Milli seconds) |
<!-- AUTO-GEN:end Git -->


### Filter table

<!-- AUTO-GEN:start Filter -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| timeout | integer | 30 | Filter command timeout (seconds, 0 = no timeout) |
| maxOutputSize | integer | 67108864 | Largest output a filter may produce (bytes, 0 = no limit) |
<!-- AUTO-GEN:end Filter -->


### SyntaxChecker table

<!-- AUTO-GEN:start SyntaxChecker -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | false | Syntax checker |
| timeout | integer | 60 | Syntax check timeout (seconds, 0 = no timeout) |
<!-- AUTO-GEN:end SyntaxChecker -->


### EditorConfig table

<!-- AUTO-GEN:start EditorConfig -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | [EditorConfig](https://editorconfig.org) support |
<!-- AUTO-GEN:end EditorConfig -->


### SmoothScroll table

<!-- AUTO-GEN:start SmoothScroll -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable smooth scrolling |
| friction | float | 80.0 | Friction coefficient (velocity decay rate) |
| airDrag | float | 2.0 | Air drag coefficient (velocity resistance) |
<!-- AUTO-GEN:end SmoothScroll -->


### KeyMapping table

Persistent key remappings per editor mode. Uses the same key notation as `:nmap`/`:imap` runtime commands.

Values can be a command name (e.g., `"save"`), a command with arguments (`"<command> <args...>"`), a key sequence (e.g., `"Escape"`, or Vim's `":w<CR>"`), a mode switch (`"mode_switch <mode>"`), or an overlay switch (`"overlay_switch command|search|rename"`). See [How to use - Runtime Key Mapping](howtouse.md#runtime-key-mapping) for the full list of right-hand-side forms.

Supported modes: `All`, `Normal`, `Insert`, `Visual`, `VisualAll`, `VisualLine`, `VisualBlock`, `Replace`, `Command`, `Filer`, `LogViewer`, `Help`, `BufferManager`, `BookmarkManager`, `BackupManager`, `RecoveryManager`, `DiffViewer`, `Config`, `References`, `DocumentSymbol`, `CallHierarchy`, `RecentFile`, `Debug`, `Terminal`, `FileTree`.

The legacy mode name `quickrun` (the QuickRun mode no longer exists) is still accepted in `mode_switch` values and runtime mapping commands, and is treated as an alias for `Normal`. Note that a `[KeyMapping.QuickRun]` section header is not accepted; use `[KeyMapping.Normal]` instead.

`[KeyMapping.All]` applies mappings to all modes (except CommandLine). Mode-specific sections override `All`.

`[KeyMapping.VisualAll]` applies mappings to all visual modes: Visual, VisualLine, and VisualBlock.

`[KeyMapping.Visual]`, `[KeyMapping.VisualLine]`, and `[KeyMapping.VisualBlock]` apply to the specific visual mode and override `VisualAll`. A command mapping in `[KeyMapping.Visual]` also runs in VisualLine and VisualBlock for keys they have no binding of their own for, such as `v`, `V` and `C-v`; a key sequence mapping does not.

Special mode sections (`Config`, `Terminal`, `FileTree`) apply mappings to the corresponding special mode and override `All`.

The filer, the help, the log viewer, the buffer manager, the bookmark manager, the backup manager, its diff viewer, the recovery manager, the recent files, the references, the document symbols, the call hierarchy and the debug viewer are shown in Normal mode, so the keys of `[KeyMapping.Normal]` and `[KeyMapping.All]` work there too. `[KeyMapping.Filer]`, `[KeyMapping.Help]`, `[KeyMapping.LogViewer]`, `[KeyMapping.BufferManager]`, `[KeyMapping.BookmarkManager]`, `[KeyMapping.BackupManager]`, `[KeyMapping.DiffViewer]`, `[KeyMapping.RecoveryManager]`, `[KeyMapping.RecentFile]`, `[KeyMapping.References]`, `[KeyMapping.DocumentSymbol]`, `[KeyMapping.CallHierarchy]` and `[KeyMapping.Debug]` apply to Normal mode in that viewer only, as Vim's `<buffer>` mappings do, and override both. The viewers' own keys, `Enter`, `l`, `v`, `h`, `i`, `.` and `D` in the filer, `q`, `{` and `}` in the help, `q` and `r` in the log viewer, `q`, `Escape`, `Enter`, `o` and `D` in the buffer manager, `q`, `Escape`, `Enter` and `D` in the bookmark manager, `q`, `Enter`, `R`, `D` and `r` in the backup manager, `q`, `Escape`, `s` and `w` in the diff viewer, `q`, `R`, `x`, `D` and `r` in the recovery manager, `q` and `Enter` in the recent files, `q`, `Escape` and `Enter` in the references and the document symbols, `q`, `Escape`, `Enter`, `i` and `o` in the call hierarchy, and `q` in the debug viewer, also override both; only the viewer's own section changes them. A `noremap` key sequence, the default, reaches the viewer's own keys only from the viewer's own section: `"C-c" = "Escape"` in `[KeyMapping.All]` does not close the buffer manager, but in `[KeyMapping.BufferManager]` it does.

`[KeyMapping.Command]` applies to every line you type into, as Vim's `cmap` does: the `:` command line, the `/` and `?` search line, and the LSP rename prompt.

When you pause partway through the keys of a mapping to a key sequence for longer than `timeoutlen` (1000 ms by default, in the `[Standard]` table), moe gives up on that mapping and runs the keys typed so far without it, as Vim does. So the first `j` of an Insert mode `"jj"` mapping is typed after the pause. In the special modes this applies to mappings to commands as well. Unlike Vim, the Normal and Visual modes keep waiting while the keys typed so far would run nothing: `Space` does nothing alone, so `"Space x" = "g g"` runs however long you pause after `Space`. After a count, a register name (`"a`), an operator or Insert mode's `Ctrl-o`, after a key that waits for a character (`f`, `r`, `m`), and in the Visual modes over a running terminal job, they give up as Vim does.

`<leader>` in a key stands for the `leader` setting of the `[Standard]` table, as Vim's `mapleader`, wherever in the file it is set:

```toml
[Standard]
leader = "Space"

[KeyMapping.Normal]
"<leader>w" = "save"   # the same as "Space w"
"<leader>q" = ":q<CR>" # Vim's notation, as in Vim's :nnoremap
"Q" = "<Nop>"          # Q does nothing
```

It only saves you from writing the key in every mapping. Like the mappings, it is not shown in Config mode. The built-in `Space r` and `Space o` do not move with it. Mapping `Space` itself, even to `<Nop>`, hides them: the mapping runs before the key after `Space` is read. With `"Space" = "<Nop>"`, a `<leader>w` typed with a pause longer than `timeoutlen` after `Space` is a plain `w`, as in Vim; without it, the keys keep waiting. In the Normal, Insert, Visual and Replace modes, a `<leader>` mapping to a command name, as `"<leader>w" = "save"` above, does not run at all then: map it to keys, as `":w<CR>"`.

```toml
# Apply to all modes (except CommandLine)
[KeyMapping.All]
"C-s" = "save"

# Mode-specific (overrides All for that mode)
[KeyMapping.Normal]
"C-s" = "save"

[KeyMapping.Insert]
"jj" = "Escape"

# Apply to all visual modes (Visual, VisualLine, VisualBlock)
[KeyMapping.VisualAll]
"C-c" = "Escape"

# Characterwise visual mode only (overrides VisualAll)
[KeyMapping.Visual]
"C-c" = "Escape"

# Line-wise visual mode only (overrides VisualAll)
[KeyMapping.VisualLine]
"C-c" = "Escape"

# Block-wise visual mode only (overrides VisualAll)
[KeyMapping.VisualBlock]
"C-c" = "Escape"

[KeyMapping.Replace]
"C-c" = "Escape"

[KeyMapping.Command]
"C-a" = "Home"

# Special modes
[KeyMapping.Config]
"C-c" = "Escape"

[KeyMapping.Terminal]
"C-c" = "Escape"

# Normal mode in the filer only
[KeyMapping.Filer]
"C-c" = "viewer-quit"

# Normal mode in the help only
[KeyMapping.Help]
"C-c" = "viewer-quit"

# Normal mode in the log viewer only
[KeyMapping.LogViewer]
"C-c" = "viewer-quit"

# Normal mode in the buffer manager only
[KeyMapping.BufferManager]
"C-c" = "viewer-quit"

# Normal mode in the bookmark manager only
[KeyMapping.BookmarkManager]
"C-c" = "viewer-quit"

# Normal mode in the backup manager only
[KeyMapping.BackupManager]
"C-c" = "viewer-quit"

# Normal mode in the diff viewer only
[KeyMapping.DiffViewer]
"C-c" = "viewer-quit"

# Normal mode in the recovery manager only
[KeyMapping.RecoveryManager]
"C-c" = "viewer-quit"

# Normal mode in the recent files only
[KeyMapping.RecentFile]
"C-c" = "viewer-quit"

# Normal mode in the references only
[KeyMapping.References]
"C-c" = "viewer-quit"

# Normal mode in the document symbols only
[KeyMapping.DocumentSymbol]
"C-c" = "viewer-quit"

# Normal mode in the call hierarchy only
[KeyMapping.CallHierarchy]
"C-c" = "viewer-quit"

# Normal mode in the debug viewer only
[KeyMapping.Debug]
"C-c" = "viewer-quit"
```

#### Inline table form (noremap, args, forced key sequences)

A bare string value (`"jj" = "Escape"`) is shorthand: it is bound to a registered command if one matches the name, otherwise replayed verbatim as a key sequence (`noremap = true`). The spaces and line breaks around a command, as a multi-line string has, are dropped, as are those around keys without a `<...>` key; beside one, each is a key too, a line break Ctrl-J. For anything the bare string cannot express, a value may instead be an inline table:

| Field | Type | Description |
|:---|:---|:---|
| `command` | string | Bind the key to a registered command, with its arguments if any. Anything else is an error: write keys in `keys`. Mutually exclusive with `keys`. |
| `keys` | string | Force a key sequence: the right-hand side is always replayed as keys, never resolved as a command. With a `<...>` key in it, it is read as Vim reads it, as a bare string is. Mutually exclusive with `command`. |
| `args` | array of strings | Arguments passed to `command` (may contain spaces, unlike the bare `"<command> <args>"` form). Only valid together with `command`. |
| `noremap` | bool (default `true`) | `true` replays the target verbatim (Vim `:noremap`); `false` expands it recursively through other user mappings (Vim `:map`), except the first key of a target that starts with the key itself, so `"a" = { keys = "ab", noremap = false }` is not recursive, as in Vim. Mappings that expand 1000 times with no key run between them fail with an error, as with Vim's `'maxmapdepth'`. One that runs a key each time it expands goes on until a key fails or `Ctrl-C` stops it, with the screen not redrawn meanwhile; it also stops, once it has run itself 100 times, if it queued 100 or more shell commands or LSP requests still to be answered, once 100,000 keys are still to run, counting those that were waiting before it began, or once a terminal window stops reading the keys it sends. |

```toml
[KeyMapping.Normal]
# Force a key sequence and expand it recursively through other mappings:
"x" = { keys = "dd", noremap = false }
# Command with a space-bearing argument:
"C-p" = { command = "quickrun", args = ["build release"] }
```

#### A count before a command with arguments

A count typed before a key bound to a command with arguments is ignored, as the arguments already say what the command does. `increment-number`, `decrement-number` and the four `visual-increment-*` / `visual-decrement-*` commands are the exception: they take the argument as the amount to add and multiply it by the count, up to 1000000. `visual-increment-progressive` and `visual-decrement-progressive` add that product to the first line, twice it to the second and so on, so later lines can get more than 1000000.

```toml
[KeyMapping.Normal]
# 3X adds 30, . after it adds 30 again, and 2. adds 2.
"X" = "increment-number 10"
```

Vim has no mapping with arguments; this matches the usual `<expr>` mapping that adds `v:count1 * 10`. As in Vim, a count given to `.` replaces the whole amount.

#### Available commands

Commands are grouped by category below. Any command name listed here can be used as the right-hand side of a `[KeyMapping]` entry.

##### File / buffer / window

| Command | Description |
|:----|:----|
| save | Save file |
| save-and-quit | Save file and close the window (as :wq) |
| save-if-modified-and-quit | Save file if modified and close the window (as :x) |
| quit-force | Quit without saving |
| close-window | Close current window (as :close) |
| close-window-force | Close window without saving (as :q!) |
| file-new | Create new empty buffer |
| file-open | Open file (enter filer) |
| file-close | Close current buffer |
| filer-open | Open file explorer |
| background | Suspend moe to the shell |
| window-next | Move to the next window |
| window-prev | Move to the last accessed window |
| window-move-left | Move to the window on the left |
| window-move-down | Move to the window below |
| window-move-up | Move to the window above |
| window-move-right | Move to the window on the right |
| window-maximize-height | Maximize window height |
| window-increase-height | Increase window height |
| window-decrease-height | Decrease window height |
| window-increase-width | Increase window width |
| window-decrease-width | Decrease window width |
| window-equalize | Equalize all window sizes |
| window-swap | Swap window with next window |
| window-new | Create a new empty buffer in a horizontally split window |
| window-quit | Quit current window (as :q) |
| window-only | Close all other windows (as :only) |
| window-split | Split current window horizontally |
| window-vsplit | Split current window vertically |
| window-to-tab-page | Move the window to a new tab page |
| tab-page-next | Go to the next tab page, or to tab page [count] |
| tab-page-prev | Go to the previous tab page, or [count] to the left |
| tab-page-last-used | Go to the tab page last gone from |

##### Mode switching

| Command | Description |
|:----|:----|
| switch-to-normal | Switch to normal mode |
| switch-to-insert | Switch to insert mode |
| switch-to-visual | Switch to visual mode |
| switch-to-visual-line | Switch to visual line mode |
| switch-to-visual-block | Switch to visual block mode |
| switch-to-replace | Switch to replace mode |
| switch-to-command | Switch to command mode |
| switch-to-search | Switch to search mode (forward) |
| switch-to-search-backward | Switch to search mode (backward) |

In a visual mode, `switch-to-visual`, `switch-to-visual-line` and `switch-to-visual-block` end it when it is already the one they name. `mode_switch <mode>` (for example `mode_switch visual`) stays in it.

##### Entering insert mode

| Command | Description |
|:----|:----|
| append | Append after cursor |
| append-end | Append at end of line |
| insert-first-non-blank | Insert at first non-blank character |
| open-line-below | Open new line below and enter insert mode |
| open-line-above | Open new line above and enter insert mode |

##### Cursor motion

| Command | Description |
|:----|:----|
| move-left | Move cursor left |
| move-backspace | Move cursor left, wrapping to the previous line |
| move-right | Move cursor right |
| move-up | Move cursor up |
| move-down | Move cursor down |
| move-up-screen-line | Move cursor up a screen line (a row of a wrapped line) |
| move-down-screen-line | Move cursor down a screen line (a row of a wrapped line) |
| page-up | Scroll page up |
| page-down | Scroll page down |
| half-page-up | Scroll half page up |
| half-page-down | Scroll half page down |
| line-home | Move to beginning of line |
| line-end | Move to end of line |
| line-first-non-blank | Move to first non-whitespace character |
| linewise-first-non-blank | Move count-1 lines down to the first non-whitespace character (linewise) |
| line-last-non-blank | Move to last non-whitespace character |
| next-line-first-non-blank | Move to next line's first non-whitespace character |
| previous-line-first-non-blank | Move to previous line's first non-whitespace character |
| goto-first-line | Go to first line |
| goto-last-line | Go to last line |
| viewport-high | Move to top of viewport |
| viewport-middle | Move to middle of viewport |
| viewport-low | Move to bottom of viewport |
| word-forward | Move to start of next word |
| word-backward | Move to start of previous word |
| word-end | Move to end of next word |
| word-end-backward | Move to end of previous word |
| wide-word-forward | Move to start of next WORD |
| wide-word-backward | Move to start of previous WORD |
| wide-word-end | Move to end of next WORD |
| wide-word-end-backward | Move to end of previous WORD |
| paragraph-forward | Move to next paragraph |
| paragraph-backward | Move to previous paragraph |
| match-bracket | Jump to matching bracket (%) |
| goto-column | Move to screen column |
| jump-back | Jump to previous position in jump list |
| jump-forward | Jump to next position in jump list |
| changelist-prev | Jump to previous change position |
| changelist-next | Jump to next change position |
| find-char | Find character forward |
| find-char-backward | Find character backward |
| till-char | Till character forward |
| till-char-backward | Till character backward |
| repeat-find | Repeat last f/F/t/T |
| repeat-find-reverse | Repeat last f/F/t/T reversed |

##### Scroll

| Command | Description |
|:----|:----|
| scroll-cursor-top | Scroll cursor to top of screen |
| scroll-cursor-center | Scroll cursor to center of screen |
| scroll-cursor-bottom | Scroll cursor to bottom of screen |
| scroll-cursor-top-first-non-blank | Scroll cursor to top of screen, to the first non-blank |
| scroll-cursor-center-first-non-blank | Scroll cursor to center of screen, to the first non-blank |
| scroll-cursor-bottom-first-non-blank | Scroll cursor to bottom of screen, to the first non-blank |
| scroll-line-down | Scroll viewport one line down |
| scroll-line-up | Scroll viewport one line up |

##### Editing

| Command | Description |
|:----|:----|
| undo | Undo last change |
| redo | Redo last undone change |
| delete-char | Delete character at cursor |
| delete-char-before | Delete character before cursor |
| delete-word | Delete word |
| delete-line | Delete line |
| delete-to-end | Delete to end of line |
| change-word | Change word |
| change-to-end | Change to end of line |
| replace-char | Replace character |
| substitute-char | Substitute character at cursor |
| substitute-line | Substitute line |
| toggle-case | Toggle case of character at cursor |
| autoindent-line | Auto indent current line by its language's rules, with or without smartIndent |
| repeat-last-change | Repeat last change |
| end-command | End the command being built |
| redraw | Clear and redraw the screen |
| join-lines | Join count lines, at least two |
| increment-number | Increment the number at or after cursor by count times the argument (1 if none) |
| decrement-number | Decrement the number at or after cursor by count times the argument (1 if none) |

##### Operators (require a motion or text object)

| Command | Description |
|:----|:----|
| operator-change | Change operator |
| operator-delete | Delete operator |
| operator-yank | Yank operator |
| operator-indent | Indent operator |
| operator-outdent | Outdent operator |
| operator-uppercase | Uppercase operator |
| operator-lowercase | Lowercase operator |
| operator-togglecase | Toggle case operator |

##### Text objects (used after an operator)

| Command | Description |
|:----|:----|
| textobject-inner | Inner text object |
| textobject-around | Around text object |
| textobject-word | Word text object |
| textobject-paren | Parenthesis text object |
| textobject-brace | Brace text object |
| textobject-bracket | Bracket text object |
| textobject-quote-single | Single quote text object |
| textobject-quote-double | Double quote text object |

##### Yank / paste / clipboard

| Command | Description |
|:----|:----|
| yank-line | Yank (copy) line |
| paste-after | Paste after cursor |
| paste-before | Paste before cursor |
| paste-after-end | Paste after cursor and leave cursor after pasted text |
| paste-before-end | Paste before cursor and leave cursor after pasted text |
| clipboard-copy | Copy selected text to system clipboard |
| clipboard-paste | Paste the system clipboard before the cursor or over the selection (as "+P) |
| clipboard-cut | Cut selected text to system clipboard |

##### Search

| Command | Description |
|:----|:----|
| search-next | Repeat the last search |
| search-prev | Repeat the last search the other way |
| search-next-select | Select next search match (gn) |
| search-prev-select | Select previous search match (gN) |
| search-word-forward | Search for word under cursor forward (*) |
| search-word-backward | Search for word under cursor backward (#) |
| search-word-forward-partial | Search for word under cursor forward, also inside words (g*) |
| search-word-backward-partial | Search for word under cursor backward, also inside words (g#) |

##### Bookmarks

| Command | Description |
|:----|:----|
| bookmark-toggle | Toggle bookmark on current line |
| bookmark-next | Jump to next bookmark |
| bookmark-prev | Jump to previous bookmark |
| bookmark-clear | Clear all bookmarks in current buffer |

##### Help

| Command | Description |
|:----|:----|
| help-section-next | Next section of the help |
| help-section-prev | Previous section of the help |

##### Filer

| Command | Description |
|:----|:----|
| filer-select | Open the file or directory under the cursor in the filer |
| filer-vsplit | Open the file under the cursor in the filer in a vertical split |
| filer-hsplit | Open the file under the cursor in the filer in a horizontal split |
| filer-info | Show details of the file under the cursor in the filer |
| filer-toggle-hidden | Show or hide the hidden files in the filer |
| filer-delete | Delete the file or directory under the cursor in the filer |

##### Buffer manager

| Command | Description |
|:----|:----|
| buffer-manager-select | Open the buffer under the cursor in the buffer manager |
| buffer-manager-delete | Delete the buffer under the cursor in the buffer manager |

##### Bookmark manager

| Command | Description |
|:----|:----|
| bookmark-manager-select | Jump to the bookmark under the cursor in the bookmark manager |
| bookmark-manager-delete | Delete the bookmark under the cursor in the bookmark manager |

##### Backup manager and diff viewer

| Command | Description |
|:----|:----|
| backup-manager-select | Show the diff with the backup under the cursor in the backup manager |
| backup-manager-restore | Restore the backup under the cursor in the backup manager |
| backup-manager-delete | Delete the backup under the cursor in the backup manager |
| backup-manager-refresh | Read the backups again in the backup manager |
| diff-viewer-toggle-view | Toggle unified/side-by-side in the diff viewer |
| diff-viewer-toggle-word | Toggle the word highlight in the diff viewer |

##### Recovery manager

| Command | Description |
|:----|:----|
| recovery-manager-restore | Restore the preserved copy under the cursor in the recovery manager |
| recovery-manager-toggle-reviewed | Mark the preserved copy under the cursor reviewed, or not, in the recovery manager |
| recovery-manager-discard | Discard the preserved copy under the cursor in the recovery manager, once D answers the question it asks |
| recovery-manager-refresh | Read the preserved copies again in the recovery manager |

##### Recent files

| Command | Description |
|:----|:----|
| recent-file-select | Open the file under the cursor in the recent files |

##### References, document symbols and call hierarchy

| Command | Description |
|:----|:----|
| references-select | Jump to the location under the cursor in the references |
| document-symbols-select | Jump to the symbol under the cursor in the document symbols |
| call-hierarchy-select | Jump to the function under the cursor in the call hierarchy |
| call-hierarchy-incoming | List the callers of the function under the cursor in the call hierarchy |
| call-hierarchy-outgoing | List what the function under the cursor calls in the call hierarchy |

##### Log viewer

| Command | Description |
|:----|:----|
| log-refresh | Refresh the log viewer |

##### Folds

| Command | Description |
|:----|:----|
| fold-open | Open fold at cursor |
| fold-close | Close fold at cursor |
| fold-toggle | Toggle fold at cursor |
| fold-open-recursive | Open folds recursively |
| fold-close-recursive | Close folds recursively |
| fold-toggle-recursive | Toggle folds recursively |
| fold-open-all | Open all folds |
| fold-close-all | Close all folds |
| fold-none | Open every fold (nofoldenable) |
| fold-normal | Show the folds as they were (foldenable) |
| fold-invert | Toggle foldenable |
| fold-reduce | Raise the fold level by count |
| fold-more | Lower the fold level by count |
| fold-create | Create fold from selection |
| fold-delete | Delete fold at cursor |
| fold-delete-all | Delete all folds |

##### Visual mode

| Command | Description |
|:----|:----|
| visual-move-left | Move left in visual mode |
| visual-move-backspace | Move left in visual mode, wrapping to the previous line |
| visual-move-right | Move right in visual mode |
| visual-move-up | Move up in visual mode |
| visual-move-down | Move down in visual mode |
| visual-move-home | Move to beginning of line in visual mode |
| visual-move-end | Move to end of line in visual mode |
| visual-move-firstnonblank | Move to first non-blank character in visual mode |
| visual-move-firstline | Move to first line in visual mode |
| visual-move-lastline | Move to last line in visual mode |
| visual-move-word | Move to next word in visual mode |
| visual-move-word-back | Move to previous word in visual mode |
| visual-move-word-end | Move to end of word in visual mode |
| visual-move-word-end-backward | Move to end of previous word in visual mode |
| visual-move-paragraph-forward | Move to next paragraph in visual mode |
| visual-move-paragraph-backward | Move to previous paragraph in visual mode |
| visual-yank | Yank visual selection |
| visual-yank-lines | Yank selected lines, or the block in Visual Block |
| visual-delete | Delete visual selection |
| visual-delete-lines | Delete selected lines, or the block in Visual Block |
| visual-delete-to-end | Delete selected lines, or the block to each line's end in Visual Block |
| visual-change | Delete selection and enter insert mode |
| visual-change-lines | Change selected lines |
| visual-change-to-end | Change selected lines, or the block to each line's end in Visual Block |
| visual-paste | Delete selection and paste register content |
| visual-paste-before | Delete selection and paste, keeping the registers |
| visual-paste-end | Delete selection, paste, and leave cursor after pasted text |
| visual-paste-before-end | Delete selection, paste, and leave cursor after pasted text (lines go above a block) |
| visual-indent | Indent visual selection |
| visual-dedent | Dedent visual selection |
| visual-joinlines | Join lines in visual selection |
| visual-uppercase | Convert visual selection to uppercase |
| visual-lowercase | Convert visual selection to lowercase |
| visual-toggle-case | Toggle case of visual selection |
| visual-replace-char | Replace visual selection with character |
| visual-surround-char | Surround visual selection with character |
| visual-filter | Filter selected lines through a command |
| visual-swap-selection | Swap cursor to other end of selection |
| visual-reselect | Reselect the previous visual area |
| visual-increment-number | Increment the first number on each selected line by count times the argument (1 if none) |
| visual-decrement-number | Decrement the first number on each selected line by count times the argument (1 if none) |
| visual-increment-progressive | Increment the numbers on the selected lines by N, 2*N, ..., N being count times the argument (1 if none) |
| visual-decrement-progressive | Decrement the numbers on the selected lines by N, 2*N, ..., N being count times the argument (1 if none) |
| visual-to-insert | Enter insert mode from visual selection |
| visual-block-append | Append after visual block selection |

##### LSP

| Command | Description |
|:----|:----|
| lsp-goto-definition | Go to definition (LSP) |
| lsp-goto-declaration | Go to declaration (LSP) |
| lsp-goto-type-definition | Go to type definition (LSP) |
| lsp-goto-implementation | Go to implementation (LSP) |
| lsp-find-references | Find all references (LSP) |
| lsp-hover | Show hover information (LSP) |
| lsp-rename | Rename symbol (LSP) |
| lsp-document-symbol | Show document symbols (LSP) |
| lsp-document-link | Follow document link at cursor (LSP) |
| lsp-selection-range | Expand selection range (LSP) |
| lsp-codelens-execute | Execute CodeLens on current line (LSP) |
| lsp-call-hierarchy | Show call hierarchy (LSP) |
| lsp-call-hierarchy-outgoing | Show outgoing call hierarchy (LSP) |

##### Git navigation

| Command | Description |
|:----|:----|
| navigate-git-next | Next git change |
| navigate-git-prev | Previous git change |
| navigate-conflict-next | Next git merge conflict |
| navigate-conflict-prev | Previous git merge conflict |

##### Macro / register

| Command | Description |
|:----|:----|
| mark-set | Set buffer-local named mark (a-z) |
| mark-line | Jump to named mark line |
| mark-exact | Jump to named mark position |
| macro-record | Start/stop macro recording |
| macro-play | Play macro from register |
| register-select | Select register for next command |

##### Insert-mode keys

| Command | Description |
|:----|:----|
| insert-backspace | Delete character before cursor (insert mode) |
| insert-delete | Delete character at cursor, or join the next line at the end (insert mode) |
| insert-newline | Insert newline (insert mode) |

##### Miscellaneous

| Command | Description |
|:----|:----|
| quickrun | Run current buffer |
| viewer-quit | Close the viewer in the window (filer, help, ...) |
| show-char-info | Show ASCII/Unicode value of character under cursor |
| open-uri | Open URI/file under cursor |

##### Command mode command aliases

The following Vim-style short names are also accepted as the right-hand side of a
`[KeyMapping]` (and `keybindings.toml` `command`) entry. They are dispatched
through the full Command mode (`:`) parser, so safety checks like the
modified-buffer guard for `:bdelete` / `:quit` apply automatically. The runtime
`:nmap` family reads them, except `saveall`, as keys, as Vim does
(`:nnoremap Q w` moves by a word).

| Alias | Description |
|:----|:----|
| bn / bnext | Show next buffer in this window |
| bp / bprev / bprevious | Show previous buffer in this window |
| bf / bfirst | Show first buffer in this window |
| bl / blast | Show last buffer in this window |
| bd / bdelete | Delete current buffer |
| filetree | Toggle FileTree sidebar |
| picker | Pick from a list filtered as you type |
| q / quit | Quit |
| qa / quitall | Quit all |
| restart | Restart moe |
| tabnew | Open a new tab page |
| tabnext | Go to the next tab page |
| tabprevious | Go to the previous tab page |
| tabfirst | Go to the first tab page |
| tablast | Go to the last tab page |
| tabclose | Close the tab page |
| tabonly | Close all other tab pages |
| terminal | Open terminal emulator (default shell) |
| tgterm | Go to the last shown terminal, or back from one |
| terms | Pick a terminal |
| termnext | Show the next terminal in this window |
| termprevious | Show the previous terminal in this window |
| w | Save current buffer |
| wa / saveall | Save all buffers |
| wq | Save and close the window |
| x / xit | Save if modified and close the window |
| wqa | Save all and quit |

Example:

```toml
[KeyMapping.Normal]
"K" = "bdelete"
"F2" = "wq"
```

Arguments after one of these names go on its `:` line: `"Space w" = "w out.txt"` runs `:w out.txt`, and `save` with arguments is `:w` too. For a command that takes a path (`w`, `wq`, `x`, `tabnew`, `filetree`), each entry of `args` stays one path, spaces and all, so `"Space w" = { command = "w", args = ["My Notes.txt"] }` writes `My Notes.txt`. The arguments of `terminal` are a shell command line, as typed after `:terminal`, so `{ command = "terminal", args = ["make test"] }` runs `make test`. Those of `picker` are the source and what `:picker` takes after it: `"Space f" = "picker files"` opens the file picker, and the words after `--` are the query it starts with, each entry of `args` whole (`{ command = "picker", args = ["oldfiles", "--", "src"] }`). A mapping that gives one of the path commands more than one path, or `picker` a source it does not have, is an error when the configuration is read.

In Insert and Replace mode, one of these leaves the mode first, as `<Esc>:w<CR>` does: `[KeyMapping.Replace] "C-s" = "w"` ends what was typed as one change, returns to Normal mode, and then runs `:w`.

#### Application order

Key mappings are resolved in two stages.

**Stage 1 — merge the configured mappings into one layer.** `moerc.toml`'s `[KeyMapping.*]` sections and the dedicated `keybindings.toml` feed the *same* per-mode tables. When the **same key in the same section** is defined in both files, the dedicated `keybindings.toml` wins (it is merged last). Entries in *different* sections do not collide at this stage.

Two names of one key are the same key here too: `C-i` and `Tab`, `C-m` and `Enter`, or `<leader>w` and the keys it stands for. Of the entries of one section that name the same key:

- A valid entry of `keybindings.toml` wins over those of `moerc.toml`.
- Within one file, the last valid entry is used. One that looks like a mistyped command name (`"C-i" = "sav"`) does not replace another, even in a mode of the section where the other is refused.
- An entry that is not used is reported as an error if it looks like a mistyped command name, or if the entry used is of the same file and does something else. What a `:` command name does is what your `[CommandAliases]` make of it.
- An entry that cannot be applied, such as one naming a removed command, is reported as an error, but not one of `moerc.toml` whose key a valid entry of `keybindings.toml` takes.

**Stage 2 — apply the merged layer over the built-in defaults**, where (for the same key in the same target mode) later overrides earlier:

1. Built-in default bindings
2. `All` (every mode except Command)
3. `VisualAll` (Visual, VisualLine, VisualBlock)
4. Mode-specific sections (`Normal`, `Visual`, `Config`, …)
5. Runtime `:nmap`/`:imap`/`:cmap` commands (session-only)

A mode-specific mapping therefore always overrides an `All` mapping for the same key **regardless of which file each came from** — the file of origin only matters when two entries target the *same* section (Stage 1). For example, `moerc.toml`'s `[KeyMapping.All] "x" = "commandA"` together with `keybindings.toml`'s `[Normal] "x" = "commandB"` resolve to **`commandB`** in Normal mode, because the per-mode section (step 4) overrides `All` (step 2).

In a viewer shown in Normal mode, such as the filer, the viewer's own built-in keys override all of the above, and the viewer's own section (`Filer`, `Help`, …) overrides those keys in turn.

When the configuration is reloaded (`moerc.toml` and `keybindings.toml` are watched for changes), this configured layer is rebuilt from scratch: removed entries take effect, and session-only `:nmap`/`:map` mappings are reset. A change to only the theme file or the Matter grammars rereads just those and keeps them. A change to only `keybindings.toml` re-applies just the key mappings: other settings changed in the session stay.

Also see [Runtime Key Mapping](howtouse.md#runtime-key-mapping) for session-only mappings.


### keybindings.toml (dedicated keymap file)

An optional file dedicated to key mappings, so they do not have to clutter `moerc.toml`. It uses exactly the same per-mode entry format as the [`[KeyMapping]` section](#keymapping-table) above, except the mode tables sit at the **top level** (the whole file is keymaps) instead of being nested under `[KeyMapping.*]`.

The file is searched in the following locations (in order):

1. `$XDG_CONFIG_HOME/moe/keybindings.toml`
2. `~/.config/moe/keybindings.toml`

These are the directories of [`moerc.toml`](#configuration-file).

The current directory is not searched, so a `keybindings.toml` inside a project you open cannot change your key mappings.

Entries here are merged on top of `moerc.toml`'s `[KeyMapping]` section. When both define the same key in the same mode, the dedicated file wins (it is loaded last). Saving the configuration from Config mode does not write the entries of this file to `moerc.toml`.

#### Format

Each section is a mode name (`All`, `Normal`, `Insert`, `Visual`, `VisualAll`, `VisualLine`, `VisualBlock`, `Replace`, `Command`, `Filer`, `LogViewer`, `Help`, `BufferManager`, `BookmarkManager`, `BackupManager`, `RecoveryManager`, `DiffViewer`, `Config`, `References`, `DocumentSymbol`, `CallHierarchy`, `RecentFile`, `Debug`, `Terminal`, `FileTree` — the same set as `[KeyMapping]`). Each entry maps a key (left-hand side) to a right-hand side that is either a bare string or an inline table, identical to the `[KeyMapping]` value forms (bare command name / key sequence / `"mode_switch <mode>"` / `"overlay_switch <overlay>"`, or `{ command = …, args = […] }` / `{ keys = …, noremap = … }`). See [KeyMapping table](#keymapping-table) for the full description of the value forms and the inline-table fields.

#### Examples

```toml
[All]
"C-q" = "quit-force"

[Normal]
"C-s" = "save"
"g d" = "lsp-goto-definition"
":" = "overlay_switch command"
# Force a key sequence and expand it recursively through other mappings:
"x" = { keys = "dd", noremap = false }
# Command with a space-bearing argument:
"C-p" = { command = "quickrun", args = ["build release"] }

[Insert]
"jj" = "Escape"

[VisualAll]
"C-c" = "mode_switch normal"
```

#### Available commands

The same commands as `[KeyMapping]` are available. See [Available commands](#available-commands) above.


### Lsp table

<!-- AUTO-GEN:start Lsp -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | false | LSP (Language Server Protocol) Client |
| timeout | integer | 30000 | Timeout in milliseconds for LSP requests |
<!-- AUTO-GEN:end Lsp -->


### Lsp.Completion table

<!-- AUTO-GEN:start Lsp.Completion -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Completion |
<!-- AUTO-GEN:end Lsp.Completion -->


### Lsp.Declaration table

<!-- AUTO-GEN:start Lsp.Declaration -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Goto Declaration |
| openWindow | bool | false | Open a new window and jump |
<!-- AUTO-GEN:end Lsp.Declaration -->


### Lsp.Definition table

<!-- AUTO-GEN:start Lsp.Definition -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Goto Definition |
| openWindow | bool | false | Open a new window and jump |
<!-- AUTO-GEN:end Lsp.Definition -->


### Lsp.TypeDefinition table

<!-- AUTO-GEN:start Lsp.TypeDefinition -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Type Definition |
| openWindow | bool | false | Open a new window and jump |
<!-- AUTO-GEN:end Lsp.TypeDefinition -->


### Lsp.Implementation table

<!-- AUTO-GEN:start Lsp.Implementation -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Implementation |
| openWindow | bool | false | Open a new window and jump |
<!-- AUTO-GEN:end Lsp.Implementation -->


### Lsp.Diagnostics table

<!-- AUTO-GEN:start Lsp.Diagnostics -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Diagnostics |
| autoHover | bool | true | Automatically show diagnostic messages in hover popup when cursor is on a diagnostic |
| autoHoverDelay | integer | 300 | Delay in milliseconds before auto hover shows (0 = no delay) |
<!-- AUTO-GEN:end Lsp.Diagnostics -->


### Lsp.SignatureHelp table

<!-- AUTO-GEN:start Lsp.SignatureHelp -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Signature Help |
| windowMinWidth | integer or "1%"-"100%" | 0 | Minimum width of the window: a number of columns, or a share of the width of moe such as "50%" (0 = `minWidth` of `[PopupWindow]`, or the default of the window). The border is not counted |
| windowMaxWidth | integer or "1%"-"100%" | 0 | Maximum width of the window: a number of columns, or a share of the width of moe such as "50%" (0 = `maxWidth` of `[PopupWindow]`, or the default of the window). It takes precedence over the minimum width. The border is not counted |
<!-- AUTO-GEN:end Lsp.SignatureHelp -->


### Lsp.DocumentFormatting table

<!-- AUTO-GEN:start Lsp.DocumentFormatting -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Document Formatting |
<!-- AUTO-GEN:end Lsp.DocumentFormatting -->


### Lsp.FoldingRange table

<!-- AUTO-GEN:start Lsp.FoldingRange -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Folding Range |
<!-- AUTO-GEN:end Lsp.FoldingRange -->


### Lsp.SelectionRange table

<!-- AUTO-GEN:start Lsp.SelectionRange -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Selection Range |
<!-- AUTO-GEN:end Lsp.SelectionRange -->


### Lsp.DocumentSymbol table

<!-- AUTO-GEN:start Lsp.DocumentSymbol -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Document Symbol |
<!-- AUTO-GEN:end Lsp.DocumentSymbol -->


### Lsp.Hover table

<!-- AUTO-GEN:start Lsp.Hover -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Hover |
| windowMaxHeight | integer or "1%"-"100%" | 0 | Maximum height of the window: a number of rows, or a share of the height of moe such as "50%" (0 = `maxHeight` of `[PopupWindow]`, or the default of the window). The border is not counted |
| windowMinWidth | integer or "1%"-"100%" | 0 | Minimum width of the window: a number of columns, or a share of the width of moe such as "50%" (0 = `minWidth` of `[PopupWindow]`, or the default of the window). The border is not counted |
| windowMaxWidth | integer or "1%"-"100%" | 0 | Maximum width of the window: a number of columns, or a share of the width of moe such as "50%" (0 = `maxWidth` of `[PopupWindow]`, or the default of the window). It takes precedence over the minimum width. The border is not counted |
<!-- AUTO-GEN:end Lsp.Hover -->


### Lsp.InlayHint table

<!-- AUTO-GEN:start Lsp.InlayHint -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Inlay Hint |
<!-- AUTO-GEN:end Lsp.InlayHint -->


### Lsp.References table

<!-- AUTO-GEN:start Lsp.References -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Find References |
<!-- AUTO-GEN:end Lsp.References -->


### Lsp.CallHierarchy table

<!-- AUTO-GEN:start Lsp.CallHierarchy -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Call Hierarchy |
<!-- AUTO-GEN:end Lsp.CallHierarchy -->


### Lsp.DocumentHighlight table

<!-- AUTO-GEN:start Lsp.DocumentHighlight -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Document Highlight |
<!-- AUTO-GEN:end Lsp.DocumentHighlight -->


### Lsp.DocumentLink table

<!-- AUTO-GEN:start Lsp.DocumentLink -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Document Link |
<!-- AUTO-GEN:end Lsp.DocumentLink -->


### Lsp.CodeLens table

<!-- AUTO-GEN:start Lsp.CodeLens -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | false | Enable LSP Code Lens |
| windowMaxHeight | integer or "1%"-"100%" | 0 | Maximum height of the window: a number of rows, or a share of the height of moe such as "50%" (0 = `maxHeight` of `[PopupWindow]`, or the default of the window). The border is not counted |
| windowMinWidth | integer or "1%"-"100%" | 0 | Minimum width of the window: a number of columns, or a share of the width of moe such as "50%" (0 = `minWidth` of `[PopupWindow]`, or the default of the window). The border is not counted |
| windowMaxWidth | integer or "1%"-"100%" | 0 | Maximum width of the window: a number of columns, or a share of the width of moe such as "50%" (0 = `maxWidth` of `[PopupWindow]`, or the default of the window). It takes precedence over the minimum width. The border is not counted |
<!-- AUTO-GEN:end Lsp.CodeLens -->


### Lsp.Rename table

<!-- AUTO-GEN:start Lsp.Rename -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Rename |
<!-- AUTO-GEN:end Lsp.Rename -->


### Lsp.SemanticTokens table

<!-- AUTO-GEN:start Lsp.SemanticTokens -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Semantic Tokens |
<!-- AUTO-GEN:end Lsp.SemanticTokens -->


### Lsp.ExecuteCommand table

<!-- AUTO-GEN:start Lsp.ExecuteCommand -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Enable LSP Execute Command |
<!-- AUTO-GEN:end Lsp.ExecuteCommand -->


### LspTraceLevel

- type: string

| Name |
|:-----------------------------|
| off |
| messages |
| verbose |


### Lsp.{languageId} table

| Name | Type | Default Value | Description |
|:-----------------------------|:-----------------------------|:---------------------------|:---------------------------|
| extensions | Array of string | | File extensions |
| command | string | | LSP server command |
| trace | LspTraceLevel | off | LSP trace level for debugging |
| settings | table | | Server-specific settings, sent as `workspace/didChangeConfiguration` and used to answer `workspace/configuration` |
| clientCommands | Array of string | | Client-side commands advertised to the server. Supported: `rust-analyzer.runSingle`, `rust-analyzer.debugSingle` (Code Lens, needs `Lsp.CodeLens` enabled). Replaces the deprecated `rustAnalyzerRunSingle` / `rustAnalyzerDebugSingle`, which are ignored when it is set |


### Lsp.{languageId}.{Feature} table

Turns an LSP feature on or off for one language. `{Feature}` is the name of any `Lsp.{Feature}` table above (e.g. `Completion`, `CodeLens`, `Diagnostics`).

| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | | Enable the feature for this language. When omitted, `Lsp.{Feature}.enable` applies |

- Only `enable` can be set per language. The other keys (`openWindow`, `autoHover`, `autoHoverDelay`) are global only.
- The per-language value takes precedence over `Lsp.{Feature}.enable`, whether it turns the feature on or off.
- `Lsp.enable = false` still turns every feature off.
- The language of a file is decided by the `extensions` of its `Lsp.{languageId}` table (or the built-in default).
- `{languageId}` must be a built-in language (`nim`, `rust`, `python`, `typescript`, `javascript`, `lua`, `go`, `c`, `cpp`) or be configured by its own `Lsp.{languageId}` table (`command`, `extensions`, ...). Any other name is reported as an unknown key.

```toml
[Lsp.CodeLens]
enable = false

# Code Lens for rust only
[Lsp.rust.CodeLens]
enable = true

# Completion for every language but nim
[Lsp.nim.Completion]
enable = false
```


Please check more [details](lsp.md)

### StartUp.FileOpen table

<!-- AUTO-GEN:start StartUp.FileOpen -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| autoSplit | bool | true | Display all buffers in multiple views if multiple paths are received when starting the editor |
| splitType | string (enum: horizontal, vertical) | vertical | The split type for `StartUp.FileOpen.autoSplit` |
<!-- AUTO-GEN:end StartUp.FileOpen -->


### FileTree table

<!-- AUTO-GEN:start FileTree -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| width | integer | 30 | Width of the FileTree sidebar in columns |
<!-- AUTO-GEN:end FileTree -->


### DiffViewer table

<!-- AUTO-GEN:start DiffViewer -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| sideBySide | bool | false | Show diffs side-by-side by default in the diff viewer |
| wordHighlight | bool | true | Highlight changed words inside changed lines in the diff viewer |
<!-- AUTO-GEN:end DiffViewer -->


### Picker table

<!-- AUTO-GEN:start Picker -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| fuzzy | bool | true | Match the picker's query fuzzily; false matches each word only unbroken |
| preview | bool | true | Preview the selected item's file |
| sortOrder | string (enum: ascending, descending) | ascending | Sort the picker's list in ascending (best on top) or descending (best at the bottom) order |
| showHiddenFiles | bool | false | Also list hidden files, and the files under hidden directories, .git included, in the files picker, and search them with grep_string and live_grep. Big hidden trees such as .git and .cache add many more files, and memory for each |
| showIgnoredFiles | bool | false | Also list the files that .gitignore, .ignore and the like leave out in the files picker, and search them with grep_string and live_grep. With no ignore file read, a hidden file that a `!` rule brought back goes unless showHiddenFiles is on too. Ignored trees such as node_modules add many more files, and memory for each |
| followSymlinks | bool | false | Follow symbolic links in the files picker: list a link to a file, and the files under a link to a directory, and search them with grep_string and live_grep |
| ignore | string array | [] | Globs of files and directories to leave out of the files picker, and out of grep_string and live_grep, in the format of rg's --glob (gitignore globs, with {a,b} alternatives). Those files stay out even with showHiddenFiles or showIgnoredFiles; a glob starting with ! is refused (write \\! for a name starting with !; in TOML, write "\\\\!name" in a basic string or '\\!name' in a literal string) |
| windowHeight | integer or "1%"-"100%" | 0 | Height of the picker: a number of rows, or a share of the height of moe such as "50%" (0 = 80% of the room above the status line). The border is not counted. Less than 4 rows counts as 4. The preview shows under the list only with 12 rows or more |
| windowWidth | integer or "1%"-"100%" | 0 | Width of the picker: a number of columns, or a share of the width of moe such as "50%" (0 = 80%). The border is not counted. Less than 22 columns counts as 22. The preview shows beside the list with 94 columns or more, else under it |
<!-- AUTO-GEN:end Picker -->


### StartUp.FileTree table

<!-- AUTO-GEN:start StartUp.FileTree -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | false | Open the fileTree sidebar automatically on startup |
<!-- AUTO-GEN:end StartUp.FileTree -->


### CommandAliases table

Define custom aliases for built-in editor commands.
Each key is the alias name, and the value is a table with `command` and optional `description`.
Built-in aliases can be overridden.

Example:
```toml
[CommandAliases]
qq = { command = "quit" }
ww = { command = "saveall", description = "Save all buffers" }
fmt = { command = "lspformat", description = "Format code with LSP" }
```

| Key | Type | Required | Description |
|:----|:-----|:---------|:------------|
| command | string | yes | Built-in command name (see table below), or an abbreviation of one the `:` line accepts (`noh` for `nohlsearch`) |
| description | string | no | Custom description shown in completion popup |

Available command names:

| Name | Description |
|:-----------------------------|:-----------------------------|
| quit | Quit |
| quitall | Quit all |
| save | Save |
| saveas | Write to filename and edit it |
| saveall | Save all |
| saveandquit | Save and quit |
| saveallandquit | Save all and quit |
| edit | Edit file |
| enew | New empty buffer |
| set | Set option |
| help | Help |
| substitute | Substitute |
| vsplit | Vertical split |
| hsplit | Horizontal split |
| new | New buffer in horizontal split |
| vnew | New buffer in vertical split |
| tabnew | Open a new tab page |
| tabnext | Go to the next tab page |
| tabprevious | Go to the previous tab page |
| tabfirst | Go to the first tab page |
| tablast | Go to the last tab page |
| tabclose | Close the tab page |
| tabonly | Close all other tab pages |
| tabmove | Move the tab page |
| tabs | List the tab pages and their windows |
| buffernext | Show next buffer in this window |
| bufferprev | Show previous buffer in this window |
| bufferfirst | Show first buffer in this window |
| bufferlast | Show last buffer in this window |
| bufferdelete | Delete buffer |
| buffer | Switch to buffer |
| stripwhitespace | Strip trailing whitespace |
| syntax | Turn syntax highlighting on or off |
| filer | Open file explorer |
| log | Open log viewer |
| quickrun | Quick run |
| buffermanager | Open buffer manager |
| backup | Open backup manager |
| recent | Open the recent files |
| nohlsearch | Clear search highlight |
| shell | Execute shell command |
| background | Pause editor |
| jumplist | Show jump list |
| changes | Show change list |
| bookmarks | Show bookmarks |
| build | Build |
| debug | Open the debug viewer |
| config | Configuration mode |
| putconfigfile | Write the settings to the config file |
| man | Show manual |
| theme | Show or change theme |
| terminal | Open terminal |
| tgterm | Go to the last shown terminal, or back from one |
| terms | Pick a terminal |
| termnext | Show next terminal in this window |
| termprevious | Show previous terminal in this window |
| close | Close current window |
| only | Close all other windows |
| lsplog | LSP log viewer |
| lspformat | LSP format |
| lsprestart | LSP restart |
| lspfold | LSP folding range |
| lspexecommand | LSP execute command |
| lspcallhierarchyincoming | LSP incoming calls |
| lspcallhierarchyoutgoing | LSP outgoing calls |


### DisabledCommandAliases table

Disable built-in command aliases.
Each entry must name a built-in default alias (`q`, `w`, `wq`, ...).
An abbreviation a command accepts on the `:` line names that command: `noh` disables `nohlsearch`, along with all of its abbreviations, and the configuration is saved with the full name.
As on the `:` line, `tabN` is `tabNext`, a name of its own that goes to the previous tab page: disabling it leaves `tabprevious` and `tabnext`.
A user alias defined in `[CommandAliases]` may reuse a disabled default's name.

Example:
```toml
[DisabledCommandAliases]
aliases = ["q", "w"]
```

| Key | Type | Required | Description |
|:----|:-----|:---------|:------------|
| aliases | Array of string | yes | Built-in command alias names to disable |


### ShellCommands table

Define shell commands that can be invoked from command mode.
Each key is the command name, and the value is a table with `command` and optional `description`.
Arguments are appended to the shell command.
Built-in commands and aliases always take priority over shell commands.
A shell command takes priority over an abbreviation of a built-in command: `noh = { command = "make" }` makes `:noh` run `make`, while `:nohl` still clears the search highlight.

Example:
```toml
[ShellCommands]
nimbuild = { command = "nimble build", description = "Build project" }
nimtest = { command = "nimble test" }
gitlog = { command = "git log --oneline -20", description = "Recent commits" }
```

| Key | Type | Required | Description |
|:----|:-----|:---------|:------------|
| command | string | yes | Shell command to execute |
| description | string | no | Custom description shown in completion popup (default: `Shell: <command>`) |

Usage:
- `:nimbuild` runs `nimble build`
- `:nimbuild --release` runs `nimble build --release`


### Filetype table

<!-- AUTO-GEN:start Filetype -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| recommendedIndent | bool | true | Indent by the settings recommended for the file type, which win over `[Standard]`: Python and Rust by 4 spaces, YAML by 2, Nim with spaces, Go with tabs. When off, YAML still uses spaces |
<!-- AUTO-GEN:end Filetype -->

`recommendedIndent` is Vim's `g:python_recommended_style` and the like for
every file type at once. It sets these; a dash leaves the setting to
`[Standard]`:

| File type | expandTab | shiftWidth |
|:---|:---|:---|
| nim | true | - |
| python | true | 4 |
| rust | true | 4 |
| yaml | true | 2 |
| go | false | 0 (use tabStop) |

Where it sets `shiftWidth`, `softTabStop` follows the shift width in effect, so
Tab indents as far as `>>` under `expandTab`; without it, Tab always inserts one
tab. `tabStop` is never changed. `.editorconfig` and `:set` in the buffer win
over it.

A file moe keeps as raw bytes, such as one in Shift_JIS, has no file type, so
`[Standard]` applies to it, also in YAML. Use `.editorconfig` or `:set expandtab`
for such files.

The indent a file already has is not looked at. In a Python or Rust file
indented with tabs, `>>`, `<<`, Ctrl-T and Ctrl-D turn all the tabs in the
line's indent into spaces, while Tab adds spaces after them. With `smartIndent`,
Enter after a block opener adds spaces to the tabs in Python and turns them into
spaces in Rust. When `tabStop` is less than 4, as by default, a tab is also less
than one indent step: at 2, `<<` takes off the width of two tabs at once, Ctrl-D
and Backspace in the indent go back to the previous multiple of 4 columns, one
or two tabs away, and `foldMethod = "indent"` and the indentation lines count
two tabs as one level. Use `indent_style = tab` in `.editorconfig`
or turn `recommendedIndent` off for such files. With `:set noexpandtab` alone
the shift width stays 4, two tabs at `tabStop` 2; `:set shiftwidth=0` as well
makes one step one tab.


### Filetype.Extension table

Pick the file type of files by their extension, as Neovim's
`vim.filetype.add({ extension = ... })`. The file type decides the syntax
highlighting and the indent settings that `recommendedIndent` in [Filetype](#filetype-table) sets,
and is what `filetype` in `[[QuickRun.entries]]` and `[[Hook.entries]]` matches.
Each key is an extension without the dot, matched case-sensitively, and each
value is a [Filetype](#filetype) name, or `none` for plain text. It takes
precedence over the built-in extensions, but not over the built-in file names
such as `Dockerfile` or `.bashrc`. Files opened after a change pick it up; open
buffers keep their file type until the file is read again (`:e!`). Language
servers still go by `extensions` in `[Lsp.{languageId}]`.

Example:
```toml
[Filetype.Extension]
foo = "java"
h = "cpp"
txt = "markdown"
log = "none"
```

To change the highlighting of one buffer only, use `:set syntax={name}`.


### Hook table

Run a command when an editor event happens: lint on save, regenerate
something, poke a dev server. Equivalent to Vim's `autocmd`, Kakoune's `hook`
or Emacs' `after-save-hook`.

`[Hook]` holds the switches, and each hook is one `[[Hook.entries]]` table.

**Experimental.** The event names, and what an event carries, may change
without a deprecation period. The plugin work has still to decide what an
editor event is, and this table should not freeze that answer ahead of it.

Every event but `BufWritePre` observes: the command runs in the background
after the fact and cannot hold up a write or a read. Hooks run one at a time, whichever file they
fired for, as they do in the editors above: what a command touches besides its
file, such as a build directory or git's index, is not something moe can know,
and two `git add` runs at once already fail on the index lock. The entries that
match one event run in the order they are written. A run still waiting to start
is replaced, in its place, by a newer one asking for the same work: the same
event, the same command lines once placeholders are expanded, and the same
directory to run them in. So `:w` held down adds no more than one run behind
the one in flight, and a command that names no file, like `make proto` below,
runs once for a `:wa` that wrote several files sharing a directory. Files in
different directories each get a run of their own, in their own directory,
unless `workingDir` is an absolute path naming one directory for all of them.
Nothing orders hooks against the editor, though: a hook that rewrites the file
it fired for races the next save, which can land before the rewrite and be
overwritten by it, and `liveReloadOfFile` then loads the result like any change
on disk; a QuickRun or `buildOnSave` started by the same write may read the
file before or during the rewrite.

`BufWritePre` is the exception: the write waits for it where the write is, as
Vim waits for a `BufWritePre` autocommand.

- The buffer goes in on standard input, in the file's own encoding and line
  endings, its last line ended even when the file's is not, and what the
  command prints on standard output replaces the buffer before it is written.
  A file that does not end in a newline still does not after it. Only the
  lines that differ are touched, so marks and folds on the rest stay, and the
  cursor and view of each window move with the text, as Neovim moves them
  across an API edit.
- What the entries of one write change, the EditorConfig trim with them, is
  one change: one `u` takes it all back, and it adds at most one position to
  the change list, the last a program or the trim changed, as Vim makes one
  undo block of what the autocommands of one write change. An Ex entry adds
  none. It stays if the write fails, as in Vim.
- Keys after the write in a mapping or a macro run once the file is written.
- The editor does not respond meanwhile. A command that runs for a moment is
  named on the status line; Ctrl-C stops it, and the file is not written, nor
  are the rest of a `:wa`. The keys typed while it ran are dropped, and so is
  the rest of the mapping or macro that wrote, as Vim drops them.
- A command that exits non-zero, times out, or prints nothing leaves the
  buffer alone. Printing nothing empties a buffer only when all its lines are
  blank. `onFail` says what the write does then: `write` (the default)
  writes the buffer as it is and says why, `abort` does not write the file.
  The entries after a failed one are not run: they were to describe text it
  never changed.
- No entry runs for a read-only buffer, one of raw bytes, or one with a
  change in progress (`<C-o>:w` in Insert mode): the text is written as it
  is, and the write says why. With a change in progress, an entry with
  `onFail = "abort"` stops the write instead; it can be made once Insert mode
  ends.
- `${file}` names the file being written, for a tool that finds its settings
  from the path (`prettier --stdin-filepath ${file}`). The command must not
  rewrite that file itself: what it prints is what is written.
- It runs for `:w`, `:wq`, `:wa`, `:saveas` and the save QuickRun makes
  (`saveBufferWhenQuickRun`), not for an auto save nor for `:w {file}` writing
  a copy of the buffer. The EditorConfig `trim_trailing_whitespace` runs after
  it.
- It runs at once, beside any `BufWritePost` still running from an earlier
  write: hooks run one at a time only in the background. The `timeout` of
  those keeps counting while the write waits.
- `timeout = 0` waits until the command ends or Ctrl-C stops it.

A `BufWritePre` entry can run a moe Ex command instead of a program: write
`exCommand` in place of `command`, as Vim's
`autocmd BufWritePre * %s/\s\+$//e` runs one.

- It edits the buffer, not a window, as Vim's `keepjumps keeppatterns` with
  `winsaveview()` around it does: the cursor and the view of each window
  move with the text, the cursor, the last search, the search and command
  histories, the jump list and the status line stay as they were, and it adds
  no position to the change list. What it changes is part of the write's one
  change, as the output of a program is. A `:s` that leaves every line as it
  was, such as
  `%s/\s*$//e` on a file with no trailing blanks, makes no change.
- Two commands may run: `stripwhitespace`, with nothing after it, and `:s`.
  - A `:s` range is `%`, line numbers or `$`, with `+`/`-` offsets
    (`1,$-1`); a closed fold does not widen it. A range that hangs on the
    cursor or a mark (none, `.`, `+1`, `,$`, `5,`, `'a`) is refused, so a forgotten `%` is
    reported at startup rather than changing one line.
    So is a range that ends above its start in every file (`10,5`, `$,$-1`),
    and one with a line no file has (`$+1`, `1-2`).
  - The flags may be `g`, `i`, `I` and `e`. The others are refused (`c`, `n`,
    `&`, `p`, `#`, `l`, `r`), and so are an empty pattern, `~` in the
    replacement (write `\~` for the character) and a leading `\=`.
  - The pattern is a regex as `/` reads it: PCRE style, not Vim's. Vim's
    `\s\+` is a blank followed by a `+` here; write `\s+`. Vim's `\<` and
    `\>` work around plain text (`\<word\>`). Anywhere else out of a
    `[...]` class they are an error, and so they are in a pattern that turns
    on `(?x)`. The case goes by `ignorecase` and `smartcase`, as for a typed
    `:s`; fix it with the `I` or `i` flag, or with `(?-i)` or `(?i)` in the
    pattern, at its start when it has a `\<` or `\>` (Vim's `\C` and `\c`
    are the letters `C` and `c` here).
  - Only built-in command names count: `[CommandAliases]` and
    `[DisabledCommandAliases]` do not change what a hook runs.
  - Colons and blanks in front of the command are skipped, as Vim skips
    them (`: %s/a/b/`). Blanks after it are kept: with no closing delimiter
    they end the pattern or the replacement (`%s/\t/    `).
- A failure, such as a `:s` without `e` that finds nothing, a range past the
  end of the file, or one backwards in it (`1,$-1` in a one-line file, as
  Vim's E493), is reported, and the write and the entries after it go on,
  as in Vim: the text is as it was before that entry, as when there is
  nothing to change, and what the entries before it changed stays. A program
  that fails still ends the chain, Ex commands after it included.
- `workingDir`, `timeout` and `onFail` are for a program and cannot be set,
  and placeholders are not expanded.

Example:
```toml
[Hook]
enable = true

# Format Go files before every write.
[[Hook.entries]]
event = "BufWritePre"
filetype = ["go"]
command = "gofmt"

# Strip trailing blanks before every write, with no program to run.
[[Hook.entries]]
event = "BufWritePre"
exCommand = "stripwhitespace"

# Turn tabs into spaces in Python files; a literal string keeps the backslash.
[[Hook.entries]]
event = "BufWritePre"
filetype = ["python"]
exCommand = '%s/\t/    /ge'

# Lint Nim files after every write and show what the linter says.
[[Hook.entries]]
event = "BufWritePost"
filetype = ["nim"]
command = "nimble check"
showOutput = true

# Something outside the editor, picked by path rather than by file type.
[[Hook.entries]]
event = "BufWritePost"
filter = "\\.proto$"
command = "make proto"
workingDir = "~/src/api"
```

<!-- AUTO-GEN:start Hook -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| enable | bool | true | Run hooks at all |
| onAutoSave | bool | false | Run BufWritePost for auto saves too (BufWritePre never runs for one) |
| exitWaitTimeout | integer | 10 | Seconds a quit waits for the BufWritePost hooks in total. 0 waits without a bound |
<!-- AUTO-GEN:end Hook -->

`event` and `command` (or, for `BufWritePre`, `exCommand`) are required; an
entry missing either is reported and dropped whole. Keys of a `[[Hook.entries]]` table:

<!-- AUTO-GEN:start Hook.entries -->
| Name | Type | Default Value | Description |
|:---|:---|:---|:---|
| event | string (enum: BufWritePre, BufWritePost, BufReadPost) | BufWritePost | Event to attach to |
| command | string |  | Command line to run (only when exCommand is not set) |
| exCommand | string |  | moe Ex command to run instead of a program: :s or :stripwhitespace (only when the event is BufWritePre) |
| filetype | string array | [] | File types this applies to, named as in Filetype (default: every type) |
| filter | string |  | Regex the file path must match (default: every path) |
| workingDir | string |  | Directory to run the command in (default: the file's) (only when exCommand is not set) |
| timeout | integer | 60 | Seconds before the command is killed. 0 waits without a bound (only when exCommand is not set) |
| onFail | string (enum: write, abort) | write | What a failed command does to the write: write (as the buffer is) or abort (only when the event is BufWritePre and exCommand is not set) |
| showOutput | bool | false | Show the command output in a horizontal split (only when the event is not BufWritePre) |
<!-- AUTO-GEN:end Hook.entries -->

Events:

| Name | Fires when |
|:-----|:-----------|
| BufWritePre | A buffer is about to be written; the command's output replaces it |
| BufWritePost | A buffer was written to disk |
| BufReadPost | A file was read into a buffer |

`BufReadPost` fires when a file is read into a buffer at the user's asking: an
open, `:e!`, a backup restored from the backup manager. A file an LSP rename
opens in the background to edit it is not one, nor is showing that buffer
later, since the file is not read again. It does not fire for a
file that was never read — `:e newfile.nim` opens a buffer for a path that does
not exist yet — nor, unlike Vim, for a change on disk picked up by
`liveReloadOfFile`: hooks run in the background, so a read hook that rewrites
its file would fire itself for as long as the file is open, and nothing tells
its change apart from another program's.

`BufWritePost` fires once per file a buffer was actually written to, whichever
write command did it — `:w` and `:wa` both count, and a file open in two buffers
still fires once. A backup restored from the backup manager is a read, not a
write: it fires `BufReadPost`. Auto save is the exception: it is timer-driven, so a hook would fire in
the middle of typing. Set `onAutoSave = true` if you want it anyway.

A quit waits for the `BufWritePost` hooks it owes: those of the write `:wq`,
`:x`, `ZZ`, `:wqa` and `:xa` make, and those of an earlier write still running.
The screen stays up with a message while they run, one after another, each
within its own `timeout`, and the wait as a whole is capped by
`exitWaitTimeout` — ten seconds by default, `0` lifts the cap. Ctrl-C quits at
once and stops them, as the cap running out does. A hook that fails meanwhile
is reported on standard error once the screen is gone, not on the status line,
which keeps saying how to stop waiting; so is each one stopped that way or kept
from starting, and the output of a `showOutput` hook. moe's exit status stays
that of the quit, since a hook observes the write rather than vetting it.
`BufReadPost` hooks are not waited for but stopped: a read is moot once the
user leaves.

Placeholders usable in `command` and `workingDir`:

| Placeholder | Expands to |
|:------------|:-----------|
| `${file}` | Full path of the file, absolute even if it was opened by a relative one |
| `${dir}` | Directory holding it |
| `${filename}` | File name with extension |
| `${basename}` | File name without extension |
| `${ext}` | Extension, without the dot |
| `${filetype}` | File type name, as used by `filetype` |

A `${...}` that is not one of these is passed through untouched.

Pass the file as `${file}` wherever the command takes it: it is absolute, so it
always starts with `/`. A program named by a placeholder is looked up on `PATH`
like any other unless it holds a `/`, which is what `${filetype}-lint` wants;
run the file itself as `${file}`. `${filename}` and `${basename}` of a file named
`--plugin=x.js` start with `-`, and a command reads them as an option — no
shell is involved, but option parsing still is.

Notes:

- The command is **not** run through a shell. It is split into an argv the way
  a shell would (single quotes, double quotes and backslash escapes are
  honoured) and executed directly, and placeholders are expanded per argument
  afterwards — so a path containing spaces stays one argument and cannot inject
  further ones. To use shell features, run a shell explicitly, and hand it the
  placeholders as arguments rather than writing them into its script:
  `command = "sh -c 'grep -c TODO \"$1\" > \"$2\"/todo.count' sh ${file} ${dir}"`.
  Inside the script, `${file}` would be script text, and a file named
  `x';rm -rf ~;'.nim` would run as a command.
- A leading `~` is expanded in `command`, in its arguments and in `workingDir`,
  since there is no shell to do it. Unlike in a shell, quoting does not keep it
  literal: the quotes are gone by the time it is expanded. Nothing else a shell
  would expand is: `$HOME`, `*` and `&&` reach the command verbatim.
- `filetype` matches the file type the file's own path gives it — the same
  detection that picks its highlighting. moe reads no modeline, and
  `.editorconfig` carries no file type. A write is matched by the path written
  to, so `:w other.txt` is matched by that path, not by the type the buffer was
  opened with. Any spelling the editor accepts elsewhere works: the display
  name (`Nim`, `JavaScriptReact`, `C++`), its abbreviations (`tsx`, `py`), or
  the lowercase `${filetype}` token. A file of no known type cannot be picked
  this way; use `filter`. `filter` is an unanchored regex matched against two
  names of the file, as Vim's autocmd patterns: the absolute path with
  directory symlinks followed, and the name shown, as opened and so relative
  when opened so. An entry applies when either matches. A full path given at
  startup and every name after a `:cd` are shortened from the first, so a
  filter on a path through a symlinked directory matches only a file opened by
  an absolute path through it. Use `^` and `$` to anchor it.
  A path that is not valid UTF-8 is matched as it would be displayed: each
  undecodable byte is one U+FFFD, so a filter over the rest of the path still
  applies.
- A successful hook says nothing. A hook that exits non-zero is reported with
  its last line of output. One that cannot be started, such as a program that
  does not exist, or that hits its `timeout` is reported with the reason, since
  the command produced no complete output to quote.
- A `command` with a quote left open is rejected at startup rather than run as
  something else.
- `showOutput` opens the output in a horizontal split without taking the focus
  or the mode, since a hook fires on its own. It is the same window `buildOnSave`
  and QuickRun report in: a later run replaces its contents rather than opening
  another split. The entries one event matches share it instead, each adding its
  output below the last, under a `==> command <==` line when more than one
  shows. Once the user quit, the output goes to standard error instead.
- A command that floods its output is not a command that hangs: only the last
  megabyte of it is kept — the part a failure quotes and `showOutput` shows —
  but all of it is read, so the command is never left blocked on a pipe nobody
  is emptying.
- A command's standard input is `/dev/null`, not the terminal: pass the file
  as an argument (`${file}`) to a tool that would otherwise read standard
  input. A `BufWritePre` command reads the buffer there instead.
- `:jobs` lists what is running or waiting, and `:jobs!` ends it: every
  command is killed, what waits is dropped, and a run midway through its entries
  stops instead of starting the next one. Give a command that can hang a real
  timeout: every hook behind it waits until it ends.
- A relative `workingDir` is taken from the file's directory, not from where
  moe was started.
- Hooks never fire for the filer, the file tree or any other utility buffer:
  the path those hold is a directory, not a file.
- An entry with an invalid field is reported at startup and dropped whole,
  rather than loaded half-configured.


### Theme table
| Name | Type | Default Value | Description |
|:-----------------------------|:-----------------------------|:---------------------------|:---------------------------|
| kind | ThemeKind | config | Theme kind |
| path | string | | A path of user theme. Without one, the default theme is used. It is relative to the directory of `moerc.toml` unless absolute. A missing `themes/dark.toml` in the moe config directory is created with the colors of `example/themes/dark.toml` when the theme is loaded, if the path is absolute (or starts with `~`). Any other missing file is an error. If the file of the theme in use has been deleted from the moe config directory, saving the configuration writes it again; for a relative path, only when its colors were edited. Also Please set `"config"` to `Theme.kind`. |

The default theme is One Dark. When fewer than 24 bits of color are drawn, it is
drawn in other colors: its 256-color version (`example/themes/one_dark_256.toml`)
in 256 colors, and those of `example/themes/dark.toml` in 8 or 16. Only the
colors on the screen change: the `[Theme]` setting and the theme file stay. A color edited, in the configuration
mode or in the theme file, is drawn as set, and the rest in the other colors. If
that would make an entry's text hard to read, the color not edited is the
theme's, or black or white if the text would still be hidden; text given the color of its own background stays hidden. A theme most of whose colors are not One Dark's is always drawn as it is in 256 or more colors.

In 8 or 16 colors, a theme's colors can become the same. For any theme but the
default one, a background that marks something, such as the selection, a search
match or the selected row of a list, is then drawn in another color if it would
look like what is around it, and text that would be hard to read is drawn in
another shade, black or white. In every theme, text drawn on another
background, such as the cursor line, the selection or a conflict, is kept
readable in the same way, and a highlight drawn over a line of its own color
takes another, so it can differ from line to line.

In every number of colors, a few entries that would be hard to see on a
background other than their own take another color there. An indentation guide on
the selection, a snippet's stop or the marked line of the picker's preview takes
the color of `whitespace`, or that highlight's text color. The details in a
completion popup on the selected row, and the numbers in the CodeLens picker,
take the row's text color. Where that is hard to see too, they take the editor's
text color, or black or white. Guides given the color of their own background stay
hidden on every other one too, but the `<` and `>` for a wide character cut by
the edge of the window still show.

Without a `path`, the default theme is built into moe and no theme file is
created. Editing its colors in the configuration mode and saving writes them to
`themes/one_dark.toml` in the directory of `moerc.toml`, and sets `path` to it. A
`one_dark.toml` that `path` does not name is not read, nor overwritten: the colors
are not saved until it is renamed. Nor are they if `[Theme]` was changed in
`moerc.toml` outside moe in the meantime: that setting is kept, unless `[Theme]`
was changed in moe too.

The default theme was `~/.config/moe/themes/dark.toml` before. Without a `path`,
that file stays in use if its colors were changed from those moe created it with,
or if it has entries moe cannot read, such as `keyword = "#ffffff"` of the old
format. One converted with `tools/migrate_theme_toml.nim` may stay in use even if
its colors were never changed. Editing its colors in the configuration mode and
saving sets `path` to it. Set `path`, or `kind = "default"`, to choose.
This is decided when moe starts: while the default theme is in use,
`liveReloadOfConf` does not watch `dark.toml`, and a change to it takes effect at
the next start.

`:theme` without a name shows the current theme: its name, or the path of a theme file that `:theme <name>` does not find by its file name. A file with invalid entries is still shown by its name, though `:theme <name>` refuses to load it. It is `default` when the configured theme failed to load and no earlier version of the file was in use, and `vscode (Theme.kind)` for the VS Code theme.

`:theme <name>` searches for `<name>.toml` in the following locations (in order):

1. `$XDG_CONFIG_HOME/moe/themes`
2. `~/.config/moe/themes`

These are the directories of [`moerc.toml`](#configuration-file).


### Color table (Theme)
Put the toml file that describes the `Colors` table in the path specified by `Theme.path` in `moerc.toml`.

moe supports 24 bit color and set in hexadecimal (`#000000` ~ `#ffffff`).
And, `termDefault` can be used for both foreground and background to use the terminal's default color.

Each entry under `[Colors]` is an inline table that sets `fg` and/or `bg`,
for example `lineNum = { fg = "#636d83", bg = "#000000" }`. The top-level
`foreground` and `background` keys override the editor's default text and
background colors. Colors a theme file leaves out are not One Dark's: they come
from the built-in dark theme (`example/themes/dark.toml`), apart from the
fallbacks described below. An entry whose `bg` is omitted inherits the top-level
`background` if its bundled `bg` is `#000000`; otherwise it keeps the bundled
`bg`, except for the fallbacks described below. A `gitConflictMarker` with only a
`bg` takes the top-level `foreground`.

An entry can also set `italic = true` (the default is `false`) to draw its text
in italics:

```toml
comment = { fg = "#636d83", bg = "#000000", italic = true }
```

The italic shape comes from the terminal and the font it uses; where either
lacks italics, the text is drawn upright. moe always asks for italics and does
not check whether the terminal supports them, so the same theme can look
different between terminals. GNU screen draws italics in reverse video. Of the
bundled themes and the ones in `example/themes`, only Monokai Classic sets
italics, for comments.

`italic` belongs to one entry. It cannot be put on `foreground` or `background`,
which are plain colors, nor on a `default` entry; setting it on an entry that
draws only a background, blanks, a frame or a guide (`currentLine`,
`currentColumn`, `pickerPreview`, `pickerPreviewLine`, `selectArea`,
`snippetTabStop`, `highlightTrailingSpaces`, `highlightFullWidthSpace`, `scrollBarThumb`,
`scrollBarTrack`, `whitespace`, `indentationLine`, `popupWindowBorder`,
`pickerBorder`, `notificationPopup*Border`, `tempMessageBorder`, and the diff
viewer's line, word and filler tints) is an error, and such an entry does not
take `italic` from the entry it falls back to. The picker's titles have their
own key, `pickerTitle`, which can be italic. `gitConflict*` and `documentHighlight*` draw text only where
syntax highlighting is off; elsewhere the text keeps its own shape, except that
conflict marker lines are drawn in the color and shape of `gitConflictMarker`
while `gitConflictTwoColor` is on. Text under a
search match, the current word, a matching paren, an `f`/`t` candidate, a
diagnostic or an LSP semantic token takes that entry's shape, as does a reserved
word such as `TODO` in a comment, so an italic comment is upright there. The
keys shared by all modes (`statusLineMode` and so on) set colors only; put
`italic` on the per-mode keys instead. The window split lines use the colors of
`lineNum`, and the frame of the Config mode's popup those of `configModePopup`;
both stay upright.

An entry can likewise set `bold = true` (the default is `false`) to draw its
text in bold:

```toml
keyword = { fg = "#c678dd", bg = "#000000", bold = true }
```

How bold looks also comes from the terminal: some draw it with a heavier font,
some with a brighter color, some both. The bundled themes and the ones in
`example/themes` set no bold, but for the light theme's `popupWindowMatchSel`.

`bold` follows the rules of `italic` above, except where this paragraph says
otherwise. It can be put on the entries for frames and guides
(`indentationLine`, `popupWindowBorder`, `pickerBorder`,
`notificationPopup*Border` and `tempMessageBorder`), since bold box-drawing
characters still join. It cannot be put on `foreground`,
`background`, a `default` entry, the keys shared by all modes, or an entry that
draws only a background or blanks (`currentLine`, `currentColumn`,
`pickerPreview`, `pickerPreviewLine`, `selectArea`, `snippetTabStop`,
`highlightTrailingSpaces`,
`highlightFullWidthSpace`, `scrollBarThumb`, `scrollBarTrack`, `whitespace`, and
the diff viewer's line, word and filler tints). The window split lines and the
frame of the Config mode's popup are bold when `lineNum` and `configModePopup`
are. A bold `popupWindowBorder` also makes the picker's frame and titles bold,
unless `pickerBorder` or `pickerTitle` sets its own `bold`.

Some entries are always drawn in bold, and `bold = false` does not change
that: the per-mode status line keys (`statusLine<Mode>Mode`, its `Label` and
`Inactive`), `tab`, `currentLineNum`, `commandLine`, `configModeSection`,
`configModePopupSelected`, `popupWindowActiveParameter`,
`sidebarGitConflictSign`, `sidebarSyntaxCheckErrSign`, `sidebarBookmarkSign`,
`helpViewerSectionHeader`, and `filerDirectory`, `filerSymlinkDir` and
`filerExecutable`. `bold = true` on those changes nothing.

#### Named colors (`[Palette]`)

The optional `[Palette]` table names a color once so it can be reused and
changed in one place. `[Colors]` may refer to a name wherever it takes a
color:

```toml
[Palette]
dimmed1 = "#3b3c35"
subtle = "termDefault"

[Colors]
lineNum = { fg = "dimmed1", bg = "termDefault" }
comment = { fg = "subtle" }
```

A name starts with an ASCII letter or `_` and continues with letters, digits,
`_` or `-`; names are case-sensitive. `termDefault` and names that are a
six-digit hex color (`abcdef`, for example) are rejected, since a color value
using them would be ambiguous. A palette value is always a literal color: it
cannot name another palette entry. `[Palette]` may come before or after
`[Colors]`.

The Config mode edits the colors themselves, not the names. It lists them only
while a theme file or the default theme without a `path` is in use, not when the
theme file failed to load. Saving keeps a
name on the entries it was written for while the palette still holds that
color; changing one entry writes that entry as a hex value and leaves the
palette values alone. Entries the file leaves out stay left out as long as they
would load as the same color. A save that changes no color does not rewrite the theme
file at all, so its comments and layout stay. Confirming a color as it was
changes nothing: an entry that is left out still follows its key. A save that
does change a color rewrites the whole file: comments are lost, and `[Palette]` entries that
failed validation when the file was read are not written back. A save
writes `italic` and `bold` on the entries the file sets them on, `false`
included, and leaves them out on the ones that inherit them.

#### Status line colors shared by all modes

`statusLineMode`, `statusLineModeLabel` and `statusLineModeInactive` set the
status line colors of every mode at once. A per-mode key overrides them, `fg`
and `bg` separately, wherever it is in the file:

```toml
[Colors]
statusLineMode = { fg = "#ffffff", bg = "#61afef" }
statusLineModeLabel = { fg = "#000000", bg = "#ffffff" }
statusLineModeInactive = { fg = "#c0c5d0", bg = "#3e4480" }
statusLineInsertMode = { bg = "#98c379" }
```

Theme files written by earlier versions list every per-mode key
(`statusLineNormalMode`, `statusLineInsertModeLabel` and so on). Remove those
lines for the shared keys to take effect. Versions that did not draw the
`Inactive` colors also wrote them out, as `{ fg = "#61afef", bg = "#ffffff" }` in
the `dark.toml` they created. Remove those lines if inactive windows get a white status
line. The Config mode edits the per-mode
colors only.

#### Migrating from the legacy format

Earlier versions used separate flat keys for foreground and background
(`lineNum = "#636d83"` / `lineNumBg = "#000000"`). User themes written in
that format can be converted with `tools/migrate_theme_toml.nim`:

```sh
nim r tools/migrate_theme_toml.nim path/to/theme.toml             # print to stdout
nim r tools/migrate_theme_toml.nim --in-place path/to/theme.toml  # rewrite in place (original saved as .bak)
nim r tools/migrate_theme_toml.nim --check path/to/theme.toml     # exit 0 if already migrated
```

The tool is idempotent — re-running it on an already-migrated file is a no-op.

Notes:

- Comments (header and inline) are not preserved; the output is rebuilt from
  the parsed TOML AST. Move any hand-written notes out of your theme file
  before running `--in-place`.
- Only the `[Colors]` section is emitted; any other top-level sections in
  the input are dropped when the tool rewrites a file. This includes
  `[Palette]`, which the tool does not know about: on a file still in the
  legacy format, `--in-place` drops it and any color name it held no longer
  resolves. A theme already in the inline-table format (the only format that
  can use `[Palette]`) passes `--check` and is returned unchanged, palette
  included.
- `--in-place` overwrites an existing `<file>.bak` without warning.

The `statusLineQuickRunMode*` keys (the QuickRun mode no longer exists) are
no longer recognized; if a theme file still contains them, they are skipped
with an unknown-key warning and can be removed.

The old Filer keys `dir` and `pcLink` are still read, as `filerDirectory` and
as `filerSymlink` and `filerSymlinkDir`. A theme that sets `fg` or `bg` of one of
the new keys ignores the old key for it. The old keys take no `italic` or `bold`;
put them on the new ones. Saving a theme writes the new keys.

#### Filer colors

The Filer and the file tree draw the selected entry with `currentFile` in place
of the entry's own color and `currentLine`, whether or not the current line
highlight is on. An italic or bold entry stays so while selected; `italic` and
`bold` on `currentFile` only add to it. Regular files use `file`; a theme that leaves out
its `fg` or `bg` takes the top-level `foreground` or `background`. Directories, symbolic
links, hidden files and executables take `filerDirectory`,
`filerSymlink`/`filerSymlinkDir`, `filerHiddenFile` and `filerExecutable` in
both.

#### Markdown colors

The `markdownHeading`, `markdownCode`, `markdownLinkUrl`,
`markdownListMarker` and `markdownFrontmatter` keys were added after the
generic syntax keys. If a theme does not set `fg`, `bg`, `italic` or `bold` for
one of them, that comes from the generic key Markdown used before:

| Markdown key | Falls back to |
|:---|:---|
| markdownHeading | builtin |
| markdownCode | specialVar |
| markdownLinkUrl | specialVar |
| markdownListMarker | operator |
| markdownFrontmatter | preprocessor |

These keys apply only to the `builtin` syntax backend. With
`Highlight.backend = "matter"`, Markdown is colored by the generic keys
instead.

#### Builtin type colors

Java's builtin types such as `int`, JS/TS's constructors such as `Array` and
rust-analyzer's `builtinType` token (`i32`, `str`) all use the `builtinType`
key. If a theme does not set `fg`, `bg`, `italic` or `bold` for it, that comes
from `builtin`, the key JS/TS used for constructors before, so Java's and
Rust's builtin types take `builtin`'s look too.

#### Yank highlight color

`yankHighlight` colors the text just yanked while `Highlight.yank` is on. Give
it a color other than `searchResult`'s, or yanking a search match shows no
change.

#### Picker colors

The picker (`:picker`) has its own keys. If a theme does not set `fg`, `bg`,
`italic` or `bold` for one of them, that comes from the key it falls back to, so a theme
written before these keys draws the picker as the completion menu:

| Picker key | Falls back to |
|:---|:---|
| picker | popupWindow |
| pickerBorder | popupWindowBorder |
| pickerTitle | pickerBorder |
| pickerSelection | popupWinCurrentLine |
| pickerMatch | popupWindowMatch |
| pickerMatchSel | popupWindowMatchSel |
| pickerDetail | popupWindowDetail |
| pickerPreview | picker |
| pickerPreviewLine | selectArea |
| pickerPreviewMatch | searchResult |

`pickerBorder`, `pickerTitle` and `pickerDetail` are drawn on the `picker`
background, and `pickerMatch` and `pickerMatchSel` on the row's: these keys
give only their foreground, italic and bold. `pickerPreview` gives only its
background, which the preview's text is drawn on in its syntax colors; a
background of the line's own, such as a code block's, stays. `pickerPreviewLine`
gives only the background of a grep hit's line in the preview, and
`pickerPreviewMatch` the colors of the search's matches in the lines it shows. A VS Code theme colors the picker as its
Quick Open (`quickInput.*`, `quickInputList.*`, `list.highlightForeground`,
`descriptionForeground`). Its frame, `widget.border`, is taken only in high
contrast themes: elsewhere it is too faint without the shadow VS Code draws, so
the border keeps moe's color, as the pop-up window's border does. Where moe's
color is hard to read on the VS Code background, each border takes the text color
of its own window (`quickInput.foreground`, `editorSuggestWidget.foreground`).
The pop-up window's details take `descriptionForeground`, and its scroll
indicator and active parameter the color of its matches.

#### Inactive status line colors

If a theme sets `statusLine<Mode>Mode` but not the `fg` or `bg` of
`statusLine<Mode>ModeInactive`, that color comes from `statusLine<Mode>Mode`. Setting either `fg` or `bg` of
`statusLine<Mode>Mode` is enough. If the result would give the inactive status
line the same `fg` and `bg`, and the theme sets one of the two, the other comes
from the opposite channel of `statusLine<Mode>Mode`, or is black or white if that
channel is `termDefault`.

A color set by a key shared by all modes counts as set by the theme, for both
the active and the inactive entry.

An `italic` or `bold` left out of `statusLine<Mode>ModeInactive` also comes
from `statusLine<Mode>Mode`.

If a theme sets neither entry, the inactive status line keeps the bundled dark
colors, as the active one does.

#### Coming from Neovim: Tree-sitter captures and LSP semantic tokens

moe has no Tree-sitter. With the `builtin` backend each language's tokenizer
puts a token in a syntax key, most of them in the table below, and an LSP server's semantic
tokens are drawn over them with the keys in the next table. moe does not read
Neovim color schemes; these tables are for writing a moe theme from one.

The Tree-sitter table maps by meaning, so it is approximate: a moe tokenizer
tells fewer kinds apart than a Tree-sitter query, and not every language's
tokenizer uses every key. A capture with no row here may still be drawn with
some key, depending on how the language's tokenizer sorts it. Every key marked
(LSP) is set only by semantic tokens, never by a tokenizer. Some keys, such as
`table`, `date`, `logError` and the other `log` keys, `markdownFrontmatter` and
`whitespace`, have no Tree-sitter counterpart and are not in the table.

Each tokenizer sorts tokens in its own way, so a key can hold more than its row
says. For example:

- Rust's `#[...]` attributes and JS/TS decorators are `preprocessor`.
- Of the tokenizers, only Java's and JS/TS's use `builtinType` (JS/TS for
  constructors such as `Array` and `Promise`; rust-analyzer's `builtinType`
  token uses it too). JS/TS's namespace objects such as `Math` and `JSON` are
  `specialVar`, and TypeScript's primitive types such as `string` and
  `number` stay `keyword`. C and C++ put `int` or `char` in
  `keyword`, and Rust, Go and Nim put builtin types such as `i32` or `string`
  in `builtin`, with builtin functions.
- Go and Lua's `nil`, Java's `null`, and JS/TS's `null` and `undefined` are
  `boolean`. JSON's `true`, `false` and `null` are `keyword`.
- The Diff tokenizer goes by the first character of a line, so the `---` and
  `+++` file headers are `diffViewerDeletedLine` and `diffViewerAddedLine`.
- `pragma` is Nim's pragma names and the `[...]` parts of log lines.
- Python's `None` is `keyword`.
- The tokenizers' escape sequences, Lua's `::label::` and gitignore patterns
  are drawn in `foreground`, so `escapeSequence`, `label` and `regexp` are
  used only by semantic tokens.

| Tree-sitter capture | moe key |
|:---|:---|
| `@variable` | identifier, variable (LSP) |
| `@variable.builtin` | specialVar, selfKeyword (LSP) |
| `@variable.parameter` | parameter (LSP) |
| `@variable.member`, `@property` | property |
| `@constant` | enumMember (LSP), constParameter (LSP) |
| `@module` | namespace (LSP) |
| `@label` | label (LSP) |
| `@string` | stringLit, string (LSP) |
| `@string.regexp` | regexp (LSP) |
| `@string.escape` | escapeSequence (LSP) |
| `@character` | charLit |
| `@boolean` | boolean |
| `@number` | decNumber, binNumber, hexNumber, octNumber |
| `@number.float` | floatNumber |
| `@type` | typeName, className (LSP), enumName (LSP), interfaceName (LSP), event (LSP) |
| `@type.builtin` | builtinType |
| `@type.definition` | typeAlias (LSP), typeParameter (LSP) |
| `@attribute` | attribute (LSP), pragma, decorator (LSP) |
| `@attribute.builtin` | builtinAttribute (LSP) |
| `@function`, `@function.call` | functionName, function (LSP) |
| `@function.builtin` | builtin |
| `@function.method` | method (LSP) |
| `@function.macro` | macro (LSP) |
| `@keyword` and its sub-captures | keyword |
| `@keyword.directive` | preprocessor |
| `@operator` | operator, arithmetic (LSP), bitwise (LSP), comparison (LSP), logical (LSP) |
| `@punctuation.delimiter` | comma (LSP), semicolon (LSP), colon (LSP), dot (LSP), punctuation (LSP) |
| `@punctuation.bracket` | parenthesis (LSP), bracket (LSP), brace (LSP), angle (LSP), attributeBracket (LSP) |
| `@punctuation.special` | macroBang (LSP) |
| `@comment` | comment, longComment (block comments) |
| `@comment.documentation` | docComment, docLongComment |
| `@comment.todo`, `@comment.note` and so on | reservedWord (the words in `Highlight.reservedWord`; with the `builtin` backend only in line comments, not in block or doc comments, and also in Diff's deleted lines) |
| `@markup.heading` | markdownHeading |
| `@markup.raw` | markdownCode, markdownCodeBlock (the background of a code block, and the text of indented code blocks, of `$$` math, and of fenced blocks that name no known language) |
| `@markup.link.url` | markdownLinkUrl |
| `@markup.list` | markdownListMarker |
| `@diff.plus`, `@diff.minus` | diffViewerAddedLine, diffViewerDeletedLine |
| `@tag` | keyword (HTML tag names) |
| `@tag.attribute` | identifier |
| `@diff.delta` | diffViewerHeader (`@@` lines), diffViewerMeta (`diff`, `index` and other meta lines) |

With `Highlight.backend = "matter"`, a language whose grammar is loaded from
`Highlight.matterGrammarFiles` puts each TextMate scope in one of `comment`,
`stringLit`, `decNumber`, `boolean`, `keyword`, `operator`, `preprocessor`,
`functionName`, `typeName`, `builtin`, `identifier` and `property`.
`reservedWord` still marks the words in comments, `markdownCodeBlock` still
gives the background of Markdown code blocks, and semantic tokens still draw
the (LSP) keys over the scopes. Languages with no grammar loaded, and Diff and
Log, keep the `builtin` tokenizers and their keys.

Neovim's `@lsp.type.<type>` groups map exactly. A token type with no row here
or in the rust-analyzer list below is not drawn, so the tokenizer's color stays.
If it also has `deprecated`, `abstract`, `declaration` or `definition`, it is
drawn in `foreground` with that style.

| `@lsp.type.*` | moe key |
|:---|:---|
| namespace | namespace |
| type, struct | typeName |
| class | className |
| enum | enumName |
| interface | interfaceName |
| typeParameter | typeParameter |
| parameter | parameter |
| variable | variable (constParameter with `readonly` or `static`) |
| property | property |
| enumMember | enumMember |
| event | event |
| function | function |
| method | method |
| macro | macro |
| keyword, modifier | keyword |
| comment | comment |
| string | string |
| number | decNumber |
| regexp | regexp |
| operator | operator |
| decorator | decorator |

These rust-analyzer token types each have a key of the same name: `lifetime`,
`attribute`, `derive`, `union`, `typeAlias`, `builtinType`, `selfKeyword`,
`selfTypeKeyword`, `formatSpecifier`, `escapeSequence`,
`invalidEscapeSequence`, `label`, `generic`, `constParameter`,
`unresolvedReference`, `punctuation`, `angle`, `arithmetic`, `bitwise`,
`brace`, `bracket`, `colon`, `comma`, `comparison`, `dot`, `logical`,
`macroBang`, `parenthesis`, `semicolon`, `attributeBracket`,
`builtinAttribute`, `deriveHelper` and `toolModule`. Its `boolean`,
`character`, `const`, `static` and `procMacro` types have no key, so they are
not drawn: the `boolean` key is used only by tokenizers.

Of the `@lsp.mod.*` modifiers, `readonly` and `static` turn a `variable` into
`constParameter`. `deprecated` draws the token struck through, `abstract` in
italic, and `declaration` and `definition` in bold. The others change nothing.

<!-- AUTO-GEN:start Colors -->
| Name | Description |
|:---|:---|
| foreground | Default foreground color (overrides `Colors.default.fg`) |
| background | Default background color (overrides `Colors.default.bg`) |
| statusLineMode | Status line in every mode (active) whose own key does not set it |
| statusLineModeLabel | Status line mode label in every mode whose own key does not set it |
| statusLineModeInactive | Status line in every mode (inactive) whose own key does not set it |
| lineNum | Line number gutter |
| currentLineNum | Current line number highlight |
| sidebarSessionModifiedSign | Sidebar: modified line sign |
| sidebarSessionInsertedSign | Sidebar: inserted line sign |
| statusLineNormalMode | Status line in Normal mode (active) |
| statusLineNormalModeLabel | Status line mode label in Normal mode |
| statusLineNormalModeInactive | Status line in Normal mode (inactive) |
| statusLineInsertMode | Status line in Insert mode (active) |
| statusLineInsertModeLabel | Status line mode label in Insert mode |
| statusLineInsertModeInactive | Status line in Insert mode (inactive) |
| statusLineVisualMode | Status line in Visual mode (active) |
| statusLineVisualModeLabel | Status line mode label in Visual mode |
| statusLineVisualModeInactive | Status line in Visual mode (inactive) |
| statusLineReplaceMode | Status line in Replace mode (active) |
| statusLineReplaceModeLabel | Status line mode label in Replace mode |
| statusLineReplaceModeInactive | Status line in Replace mode (inactive) |
| statusLineFilerMode | Status line in the filer (active) |
| statusLineFilerModeLabel | Status line mode label in the filer |
| statusLineFilerModeInactive | Status line in the filer (inactive) |
| statusLineExMode | Status line in Command mode (active) |
| statusLineExModeLabel | Status line mode label in Command mode |
| statusLineExModeInactive | Status line in Command mode (inactive) |
| statusLineLogViewerMode | Status line in Log viewer mode (active) |
| statusLineLogViewerModeLabel | Status line mode label in Log viewer mode |
| statusLineLogViewerModeInactive | Status line in Log viewer mode (inactive) |
| statusLineHelpMode | Status line in Help mode (active) |
| statusLineHelpModeLabel | Status line mode label in Help mode |
| statusLineHelpModeInactive | Status line in Help mode (inactive) |
| statusLineBufferManagerMode | Status line in the buffer manager (active) |
| statusLineBufferManagerModeLabel | Status line mode label in the buffer manager |
| statusLineBufferManagerModeInactive | Status line in the buffer manager (inactive) |
| statusLineBookmarkManagerMode | Status line in the bookmark manager (active) |
| statusLineBookmarkManagerModeLabel | Status line mode label in the bookmark manager |
| statusLineBookmarkManagerModeInactive | Status line in the bookmark manager (inactive) |
| statusLineBackupManagerMode | Status line in the backup manager (active) |
| statusLineBackupManagerModeLabel | Status line mode label in the backup manager |
| statusLineBackupManagerModeInactive | Status line in the backup manager (inactive) |
| statusLineRecoveryManagerMode | Status line in the recovery manager (active) |
| statusLineRecoveryManagerModeLabel | Status line mode label in the recovery manager |
| statusLineRecoveryManagerModeInactive | Status line in the recovery manager (inactive) |
| statusLineDiffViewerMode | Status line in the diff viewer (active) |
| statusLineDiffViewerModeLabel | Status line mode label in the diff viewer |
| statusLineDiffViewerModeInactive | Status line in the diff viewer (inactive) |
| statusLineRecentFileMode | Status line in the recent files (active) |
| statusLineRecentFileModeLabel | Status line mode label in the recent files |
| statusLineRecentFileModeInactive | Status line in the recent files (inactive) |
| statusLineDebugMode | Status line in the debug viewer (active) |
| statusLineDebugModeLabel | Status line mode label in the debug viewer |
| statusLineDebugModeInactive | Status line in the debug viewer (inactive) |
| statusLineConfigMode | Status line in Configuration mode (active) |
| statusLineConfigModeLabel | Status line mode label in Configuration mode |
| statusLineConfigModeInactive | Status line in Configuration mode (inactive) |
| statusLineReferencesMode | Status line in the references (active) |
| statusLineReferencesModeLabel | Status line mode label in the references |
| statusLineReferencesModeInactive | Status line in the references (inactive) |
| statusLineDocumentSymbolMode | Status line in the document symbols (active) |
| statusLineDocumentSymbolModeLabel | Status line mode label in the document symbols |
| statusLineDocumentSymbolModeInactive | Status line in the document symbols (inactive) |
| statusLineCallHierarchyMode | Status line in the call hierarchy (active) |
| statusLineCallHierarchyModeLabel | Status line mode label in the call hierarchy |
| statusLineCallHierarchyModeInactive | Status line in the call hierarchy (inactive) |
| statusLineTerminalMode | Status line in Terminal mode (active) |
| statusLineTerminalModeLabel | Status line mode label in Terminal mode |
| statusLineTerminalModeInactive | Status line in Terminal mode (inactive) |
| statusLineFileTreeMode | Status line in File tree mode (active) |
| statusLineFileTreeModeLabel | Status line mode label in File tree mode |
| statusLineFileTreeModeInactive | Status line in File tree mode (inactive) |
| statusLineGitChangedLines | Status line git changed-lines counter |
| statusLineGitBranch | Status line git branch name |
| tab | Tab title and tab page number in the tab line |
| currentTab | Current tab title and tab page number in the tab line |
| commandLine | Command line |
| errorMessage | Error message |
| warnMessage | Warning message |
| searchResult | Search result highlight |
| findCharMatch | f/F/t/T character match highlight |
| selectArea | Visual mode selection |
| keyword | Syntax: keyword |
| functionName | Syntax: function name |
| typeName | Syntax: type name |
| boolean | Syntax: boolean literal |
| specialVar | Syntax: special variable |
| builtin | Syntax: builtin |
| charLit | Syntax: character literal |
| stringLit | Syntax: string literal |
| binNumber | Syntax: binary number literal |
| decNumber | Syntax: decimal number literal |
| floatNumber | Syntax: floating-point number literal |
| hexNumber | Syntax: hexadecimal number literal |
| octNumber | Syntax: octal number literal |
| comment | Syntax: line comment |
| longComment | Syntax: block/long comment |
| docComment | Syntax: documentation comment |
| docLongComment | Syntax: long documentation comment |
| whitespace | Syntax: whitespace indicator |
| preprocessor | Syntax: preprocessor directive |
| pragma | Syntax: pragma |
| identifier | Syntax: identifier |
| table | Syntax: TOML table header |
| date | Syntax: date literal |
| logError | Log file error level |
| logWarning | Log file warning level |
| logInfo | Log file info/debug level |
| logUuid | Log file UUID |
| operator | Syntax: operator |
| property | Syntax: property |
| markdownCodeBlock | Markdown code block |
| markdownHeading | Markdown heading marker |
| markdownCode | Markdown inline code and code fence |
| markdownLinkUrl | Markdown link URL |
| markdownListMarker | Markdown list marker |
| markdownFrontmatter | Markdown frontmatter |
| namespace | LSP semantic token: namespace |
| className | LSP semantic token: class name |
| enumName | LSP semantic token: enum name |
| enumMember | LSP semantic token: enum member |
| interfaceName | LSP semantic token: interface name |
| typeParameter | LSP semantic token: type parameter |
| parameter | LSP semantic token: parameter |
| variable | LSP semantic token: variable |
| string | LSP semantic token: string |
| event | LSP semantic token: event |
| function | LSP semantic token: function |
| method | LSP semantic token: method |
| macro | LSP semantic token: macro |
| regexp | LSP semantic token: regular expression |
| decorator | LSP semantic token: decorator |
| angle | LSP semantic token: angle bracket |
| arithmetic | LSP semantic token: arithmetic operator |
| attribute | LSP semantic token: attribute |
| attributeBracket | LSP semantic token: attribute bracket |
| bitwise | LSP semantic token: bitwise operator |
| brace | LSP semantic token: brace |
| bracket | LSP semantic token: bracket |
| builtinAttribute | LSP semantic token: builtin attribute |
| builtinType | Syntax and LSP semantic token: builtin type |
| colon | LSP semantic token: colon |
| comma | LSP semantic token: comma |
| comparison | LSP semantic token: comparison operator |
| constParameter | LSP semantic token: const parameter |
| derive | LSP semantic token: derive |
| deriveHelper | LSP semantic token: derive helper |
| dot | LSP semantic token: dot |
| escapeSequence | LSP semantic token: escape sequence |
| invalidEscapeSequence | LSP semantic token: invalid escape sequence |
| formatSpecifier | LSP semantic token: format specifier |
| generic | LSP semantic token: generic |
| label | LSP semantic token: label |
| lifetime | LSP semantic token: lifetime |
| logical | LSP semantic token: logical operator |
| macroBang | LSP semantic token: macro bang (`!`) |
| parenthesis | LSP semantic token: parenthesis |
| punctuation | Syntax: punctuation |
| selfKeyword | LSP semantic token: `self` keyword |
| selfTypeKeyword | LSP semantic token: `Self` type keyword |
| semicolon | LSP semantic token: semicolon |
| typeAlias | LSP semantic token: type alias |
| toolModule | LSP semantic token: tool module |
| union | LSP semantic token: union |
| unresolvedReference | LSP semantic token: unresolved reference |
| inlayHint | LSP inlay hint |
| codeLens | LSP code lens |
| currentFile | Filer and file tree: selected entry |
| file | Filer and file tree: regular file entry |
| popupWindow | Pop-up window |
| popupWinCurrentLine | Pop-up window current line |
| popupWindowBorder | Pop-up window border |
| popupWindowDetail | Pop-up window detail text |
| popupWindowScrollBar | Pop-up window scroll indicator |
| popupWindowActiveParameter | Pop-up window active parameter (signature help) |
| popupWindowMatch | Pop-up window: characters a query matched |
| popupWindowMatchSel | Pop-up window: characters a query matched on the current line |
| picker | Picker: background, query and items |
| pickerBorder | Picker: border and rules |
| pickerTitle | Picker: titles on the border |
| pickerSelection | Picker: selected item |
| pickerMatch | Picker: characters the query or the live search matched |
| pickerMatchSel | Picker: characters the query or the live search matched in the selected item |
| pickerDetail | Picker: prompt mark, item count and notes |
| pickerPreview | Picker: preview background |
| pickerPreviewLine | Picker: the hit's line in the preview |
| pickerPreviewMatch | Picker: a match of the search in the preview |
| notificationPopupInfo | Notification popup: info body |
| notificationPopupInfoBorder | Notification popup: info border |
| notificationPopupWarning | Notification popup: warning body |
| notificationPopupWarningBorder | Notification popup: warning border |
| notificationPopupError | Notification popup: error body |
| notificationPopupErrorBorder | Notification popup: error border |
| replaceText | Replace command replacement text |
| yankHighlight | Text just yanked (Highlight.yank) |
| parenPair | Matching bracket pair highlight |
| currentWord | Other occurrences of the word under cursor |
| snippetTabStop | Active snippet tabstop placeholder (completion snippet Tab cycling) |
| highlightFullWidthSpace | Full-width space highlight |
| highlightTrailingSpaces | Trailing whitespace highlight |
| reservedWord | Reserved word highlight |
| syntaxCheckInfo | Syntax checker: info diagnostic |
| syntaxCheckHint | Syntax checker: hint diagnostic |
| syntaxCheckWarn | Syntax checker: warning diagnostic |
| syntaxCheckErr | Syntax checker: error diagnostic |
| gitConflict | Git conflict block (single-color fallback when gitConflictTwoColor = false) |
| gitConflictMarker | Git conflict marker lines (`<<<<<<<`, `\|\|\|\|\|\|\|`, `=======`, `>>>>>>>`) |
| gitConflictOurs | Git conflict: "ours" side |
| gitConflictBase | Git conflict: diff3 "base" side |
| gitConflictTheirs | Git conflict: "theirs" side |
| backupManagerCurrentLine | Backup manager: current line |
| recoveryManagerCurrentLine | Recovery manager: current line |
| diffViewerAddedLine | Diff file buffer: added line |
| diffViewerDeletedLine | Diff file buffer: deleted line |
| configModeCurrentLine | Configuration mode: current line |
| currentLine | Editor current line background (bg-only) |
| currentColumn | Editor current column background (bg-only) |
| foldingLine | Folded-region indicator line |
| sidebarGitAddedSign | Sidebar: git added sign |
| sidebarGitDeletedSign | Sidebar: git deleted sign |
| sidebarGitChangedSign | Sidebar: git changed sign |
| sidebarGitConflictSign | Sidebar: git conflict sign |
| sidebarSyntaxCheckInfoSign | Sidebar: syntax checker info sign |
| sidebarSyntaxCheckHintSign | Sidebar: syntax checker hint sign |
| sidebarSyntaxCheckWarnSign | Sidebar: syntax checker warning sign |
| sidebarSyntaxCheckErrSign | Sidebar: syntax checker error sign |
| sidebarBookmarkSign | Sidebar: bookmark sign |
| viewerHeader | Viewer common: header |
| viewerSelectedLine | Viewer common: selected line |
| viewerEmptyMessage | Viewer common: empty-state message |
| filerDirectory | Filer and file tree: directory entry |
| filerSymlink | Filer and file tree: symbolic link entry |
| filerSymlinkDir | Filer and file tree: symbolic link to directory |
| filerHiddenFile | Filer and file tree: hidden file entry |
| filerExecutable | Filer and file tree: executable file entry |
| bufferManagerActive | Buffer manager: active buffer |
| bufferManagerModified | Buffer manager: modified buffer |
| configModeSection | Configuration mode: section header |
| configModeEditMode | Configuration mode: edit mode indicator |
| configModePopup | Configuration mode: popup body and border |
| configModePopupSelected | Configuration mode: popup selected entry |
| diffViewerHeader | Diff viewer: header |
| diffViewerMeta | Diff viewer: metadata line |
| diffViewerAddedWord | Diff viewer: changed word background on added line |
| diffViewerDeletedWord | Diff viewer: changed word background on deleted line |
| diffViewerAddedLineBg | Diff viewer: added line background |
| diffViewerDeletedLineBg | Diff viewer: deleted line background |
| diffViewerFiller | Diff viewer: empty filler for side-by-side |
| recentFileMissing | Recent files: missing file entry |
| debugViewerSectionHeader | Debug viewer: section header |
| referencesViewerHeader | References viewer: header (unused) |
| documentSymbolViewerHeader | Document symbol viewer: header (unused) |
| callHierarchyViewerHeader | Call hierarchy viewer: header (unused) |
| helpViewerSectionHeader | Help viewer: section header |
| indentationLine | Indentation guide line |
| invalidByte | Byte that does not decode, shown as <e3> |
| scrollBarThumb | Scroll bar thumb (handle) |
| scrollBarTrack | Scroll bar track (background) |
| documentHighlightText | LSP document highlight: text occurrence |
| documentHighlightRead | LSP document highlight: read access |
| documentHighlightWrite | LSP document highlight: write access |
| tempMessageBorder | Temporary message area border |
<!-- AUTO-GEN:end Colors -->
