# How to use

# Table of Contents

- [Starting](#starting)
- [Exiting](#exiting)
- [Normal Mode](#normal-mode)
- [Register](#register)
- [Visual Mode](#visual-mode)
- [Replace Mode](#replace-mode)
- [Insert Mode](#insert-mode)
- [Backupmanager Mode](#backupmanager-mode)
- [Recoverymanager Mode](#recoverymanager-mode)
- [References Mode](#references-mode)
- [Call Hierarchy Mode](#call-hierarchy-mode)
- [Filer Mode](#filer-mode)
- [FileTree Mode](#filetree-mode)
- [Buffer Manager Mode](#buffer-manager-mode)
- [Bookmark Manager Mode](#bookmark-manager-mode)
- [Document Symbol Mode](#document-symbol-mode)
- [Log Viewer Mode](#log-viewer-mode)
- [Recent File Mode](#recent-file-mode)
- [Debug Mode](#debug-mode)
- [Terminal Mode](#terminal-mode)
- [Configuration Mode](#configuration-mode)
- [Command Mode](#command-mode)
- [Editing the command line](#editing-the-command-line)
- [Picker](#picker)
- [Runtime Key Mapping](#runtime-key-mapping)


## Starting

```
moe [arguments] [file ..]
command | moe [-] [arguments] [file ..]
```

| Argument | Description |
|---|---|
| `+N` | Start the first file at line N (the last line if it has fewer) |
| `+` | Start the first file at the last line |
| `+/pat` or `+/pat/` | Start the first file at the next line matching `pat`. `pat` becomes the last search, so `n` goes on to the next match. `+/` repeats the last search |
| `+{command}` | Run an Ex command on the first file, as `:{command}` does (`+$-5`, `+set number`, `+set syntax=java`) |
| `-` | Before any file name: show the text piped into moe, not the first file. `/dev/stdin` means the same |
| `--` | Every argument after this is a file name, even one that starts with `+` or `-` |
| `-R` | Readonly mode |

Like Vim, `+N` and `+/pat` put the cursor on the first non-blank of the line. `+N` wins over the remembered cursor position, and `+/pat` searches on from it (from the top when it is on the first line). Several `+` arguments run in the order given, and are not added to the command line history.

With several files and `StartUp.FileOpen.autoSplit` (the default), each file opens in its own window and the cursor starts in the first file's window. The `+` arguments run there, once every file is open.

Text piped into moe, as in `ls | moe`, opens in a buffer without a name once the command has ended. The output of moe itself must be the terminal: `ls | moe > file` is refused. If reading fails midway, the part read is opened with a warning. If nothing could be read, moe opens the files it was given with a warning, and without any it ends with the error. Piped text counts as unsaved work, except with `-R`: `:q` and `:qa` refuse to drop it, and `:wqa` writes the other files but stays until `:w {file}` gave it a name. With files as well, the first file is shown and the piped text is only in the buffer list. With `-` before the files it is the other way round: the piped text is shown in a single window, whatever `StartUp.FileOpen.autoSplit` says, the files are only in the buffer list, and the `+` arguments act on the piped text, even when the command printed nothing. The piped text is also shown this way when the first file cannot be read, if the command printed anything. `:restart` cannot bring piped text back: the pipe is not read again, so the restarted moe drops it.

## Exiting


<details open >
  <summary>Check the command line</summary>

<!-- AUTO-GEN:start Exiting -->
| Keys | Description |
|:---|:---|
| <kbd>**:**</kbd> <kbd>**w**</kbd> | Write file |
| <kbd>**:**</kbd> <kbd>**q**</kbd> | Quit |
| <kbd>**:**</kbd> <kbd>**w**</kbd> <kbd>**q**</kbd> | Write and close the window |
| <kbd>**:**</kbd> <kbd>**x**</kbd> OR <kbd>**:**</kbd> <kbd>**x**</kbd> <kbd>**i**</kbd> <kbd>**t**</kbd> | Write if modified and close the window |
| <kbd>**:**</kbd> <kbd>**q**</kbd> <kbd>**!**</kbd> | Force quit |
| <kbd>**:**</kbd> <kbd>**q**</kbd> <kbd>**a**</kbd> | Quit all windows |
| <kbd>**:**</kbd> <kbd>**w**</kbd> <kbd>**q**</kbd> <kbd>**a**</kbd> | Write and quit all windows |
| <kbd>**:**</kbd> <kbd>**q**</kbd> <kbd>**a**</kbd> <kbd>**!**</kbd> | Force quit all windows |
| <kbd>**:**</kbd> <kbd>**w**</kbd> <kbd>**!**</kbd> | Force write |
| <kbd>**:**</kbd> <kbd>**w**</kbd> <kbd>**q**</kbd> <kbd>**!**</kbd> | Force write and close the window |
| <kbd>**:**</kbd> <kbd>**x**</kbd> <kbd>**!**</kbd> | Force write if modified and close the window |
| <kbd>**:**</kbd> <kbd>**w**</kbd> <kbd>**q**</kbd> <kbd>**a**</kbd> <kbd>**!**</kbd> | Force write and quit all windows |
| <kbd>**:**</kbd> <kbd>**c**</kbd> <kbd>**q**</kbd> | Quit with non-zero exit code |
| <kbd>**:**</kbd> <kbd>**r**</kbd> <kbd>**e**</kbd> <kbd>**s**</kbd> <kbd>**t**</kbd> <kbd>**a**</kbd> <kbd>**r**</kbd> <kbd>**t**</kbd> | Quit all windows and start moe again with the files and options it was started with (+ commands are not run again) |
| <kbd>**:**</kbd> <kbd>**r**</kbd> <kbd>**e**</kbd> <kbd>**s**</kbd> <kbd>**t**</kbd> <kbd>**a**</kbd> <kbd>**r**</kbd> <kbd>**t**</kbd> <kbd>**!**</kbd> | Discard changes, quit all windows and start moe again |
<!-- AUTO-GEN:end Exiting -->

</details>


## Normal mode

<details open>
  <summary>The Default Mode</summary>

<!-- AUTO-GEN:start NormalMode -->
| Keys | Description |
|:---|:---|
| <kbd>**h**</kbd> | Go left |
| <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**k**</kbd> | Go up |
| <kbd>**l**</kbd> | Go right |
| <kbd>**g**</kbd> <kbd>**j**</kbd> | Go down a screen line |
| <kbd>**g**</kbd> <kbd>**k**</kbd> | Go up a screen line |
| <kbd>**w**</kbd> | Go forwards to the start of a word |
| <kbd>**e**</kbd> | Go forwards to the end of a word |
| <kbd>**g**</kbd> <kbd>**e**</kbd> | Go backwards to the end of a word |
| <kbd>**b**</kbd> | Go backwards to the start of a word |
| <kbd>**W**</kbd> | Go forwards to the start of a WORD |
| <kbd>**E**</kbd> | Go forwards to the end of a WORD |
| <kbd>**g**</kbd> <kbd>**E**</kbd> | Go backwards to the end of a WORD |
| <kbd>**B**</kbd> | Go backwards to the start of a WORD |
| <kbd>**r**</kbd> | Replace a character at the cursor |
| <kbd>**Page Up**</kbd> | Page Up |
| <kbd>**Page Down**</kbd> | Page Down |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first line |
| <kbd>**g**</kbd> <kbd>**_**</kbd> | Go to the last non-blank character of the line |
| <kbd>**g**</kbd> <kbd>**;**</kbd> | Go to the previous change position |
| <kbd>**g**</kbd> <kbd>**,**</kbd> | Go to the next change position |
| <kbd>**G**</kbd> | Go to the last line |
| <kbd>**0**</kbd> | Go to the first character of the line |
| <kbd>**$**</kbd> | Go to the end of the line |
| <kbd>**\|**</kbd> | Go to the screen column |
| <kbd>**^**</kbd> | Go to the first non-blank character of the line |
| <kbd>**{**</kbd> | Go to the previous blank line |
| <kbd>**}**</kbd> | Go to the next blank line |
| <kbd>**H**</kbd> | Move to the top line of the screen |
| <kbd>**M**</kbd> | Move to the center line of the screen |
| <kbd>**L**</kbd> | Move to the bottom line of the screen |
| <kbd>**Ctrl**</kbd> <kbd>**b**</kbd> | Page Up |
| <kbd>**Ctrl**</kbd> <kbd>**f**</kbd> | Page Down |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Half Page Up |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> | Half Page Down |
| <kbd>**Ctrl**</kbd> <kbd>**e**</kbd> | Scroll one line down |
| <kbd>**Ctrl**</kbd> <kbd>**y**</kbd> | Scroll one line up |
| <kbd>**Ctrl**</kbd> <kbd>**l**</kbd> | Clear and redraw the screen |
| <kbd>**%**</kbd> | Move to matching pair of paren |
| <kbd>**d**</kbd> <kbd>**$**</kbd> OR <kbd>**D**</kbd> | Delete until the end of the line |
| <kbd>**C**</kbd> | Change until the end of the line |
| <kbd>**y**</kbd> <kbd>**y**</kbd> OR <kbd>**Y**</kbd> | Copy a line |
| <kbd>**y**</kbd> <kbd>**{**</kbd> | Yank to the previous blank line |
| <kbd>**y**</kbd> <kbd>**}**</kbd> | Yank to the next blank line |
| <kbd>**y**</kbd> <kbd>**l**</kbd> | Yank a character |
| <kbd>**y**</kbd> <kbd>**t**</kbd> <kbd>**Any key**</kbd> | Yank characters to a any character |
| <kbd>**p**</kbd> | Paste the clipboard |
| <kbd>**P**</kbd> | Paste the clipboard before the cursor |
| <kbd>**g**</kbd> <kbd>**p**</kbd> | Paste and leave the cursor after the pasted text |
| <kbd>**g**</kbd> <kbd>**P**</kbd> | Paste before the cursor and leave the cursor after the pasted text |
| <kbd>**n**</kbd> | Repeat the last search |
| <kbd>**N**</kbd> | Repeat the last search the other way |
| <kbd>**g**</kbd> <kbd>**n**</kbd> | Go to next search match and select it visually |
| <kbd>**g**</kbd> <kbd>**N**</kbd> | Go to previous search match and select it visually |
| <kbd>**d**</kbd> <kbd>**g**</kbd> <kbd>**n**</kbd> | Delete next search match |
| <kbd>**d**</kbd> <kbd>**g**</kbd> <kbd>**N**</kbd> | Delete previous search match |
| <kbd>**g**</kbd> <kbd>**v**</kbd> | Reselect the previous Visual area in its mode |
| <kbd>**]**</kbd> <kbd>**c**</kbd> | Jump to next git change hunk |
| <kbd>**[**</kbd> <kbd>**c**</kbd> | Jump to previous git change hunk |
| <kbd>**]**</kbd> <kbd>**x**</kbd> | Jump to next git merge conflict block |
| <kbd>**[**</kbd> <kbd>**x**</kbd> | Jump to previous git merge conflict block |
| <kbd>**:**</kbd> | Start command mode |
| <kbd>**u**</kbd> | Undo |
| <kbd>**Ctrl**</kbd> <kbd>**r**</kbd> | Redo |
| <kbd>**Ctrl**</kbd> <kbd>**a**</kbd> | Increase the number at or after the cursor by count |
| <kbd>**Ctrl**</kbd> <kbd>**x**</kbd> | Decrease the number at or after the cursor by count |
| <kbd>**>**</kbd> | Indent |
| <kbd>**<**</kbd> | Unindent |
| <kbd>**=**</kbd> <kbd>**=**</kbd> | Auto indent |
| <kbd>**J**</kbd> | Join lines |
| <kbd>**d**</kbd> <kbd>**d**</kbd> | Delete a line |
| <kbd>**x**</kbd> | Delete current character; with `autoDeleteParen`, both of adjacent matching brackets or quotes when on the first |
| <kbd>**X**</kbd> | Delete the character before the cursor; with `autoDeleteParen`, both of adjacent matching brackets or quotes when between them |
| <kbd>**d**</kbd> <kbd>**h**</kbd> | Delete the character before the cursor |
| <kbd>**~**</kbd> | Toggle case of character under cursor |
| <kbd>**g**</kbd> <kbd>**u**</kbd> | Lowercase (operator) |
| <kbd>**g**</kbd> <kbd>**U**</kbd> | Uppercase (operator) |
| <kbd>**g**</kbd> <kbd>**~**</kbd> | Toggle case (operator) |
| <kbd>**S**</kbd> OR <kbd>**c**</kbd> <kbd>**c**</kbd> | Delete the characters in the current line and start insert mode |
| <kbd>**s**</kbd> OR <kbd>**c**</kbd> <kbd>**l**</kbd> | Delete the current character and enter insert mode |
| <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**"**</kbd> | Delete the inside of double quotes and enter insert mode |
| <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**'**</kbd> | Delete the inside of single quotes and enter insert mode |
| <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**w**</kbd> | Delete the current word and enter insert mode |
| <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**W**</kbd> | Delete the current WORD and enter insert mode |
| <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**(**</kbd> OR <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**)**</kbd> | Delete the inside of round brackets and enter insert mode |
| <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**[**</kbd> OR <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**]**</kbd> | Delete the inside of square brackets and enter insert mode |
| <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**{**</kbd> OR <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**}**</kbd> | Delete the inside of curly brackets and enter insert mode |
| <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**"**</kbd> | Delete around double quotes and enter insert mode |
| <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**'**</kbd> | Delete around single quotes and enter insert mode |
| <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**w**</kbd> | Delete a word (with surrounding whitespace) and enter insert mode |
| <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**W**</kbd> | Delete a WORD (with surrounding whitespace) and enter insert mode |
| <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**(**</kbd> OR <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**)**</kbd> | Delete around round brackets and enter insert mode |
| <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**[**</kbd> OR <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**]**</kbd> | Delete around square brackets and enter insert mode |
| <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**{**</kbd> OR <kbd>**c**</kbd> <kbd>**a**</kbd> <kbd>**}**</kbd> | Delete around curly brackets and enter insert mode |
| <kbd>**c**</kbd> <kbd>**f**</kbd> <kbd>**Any key**</kbd> | Delete characters to the any character and enter insert mode |
| <kbd>**c**</kbd> <kbd>**t**</kbd> <kbd>**Any key**</kbd> | Delete characters until the character and enter insert mode |
| <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**"**</kbd> | Delete the inside of double quotes |
| <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**'**</kbd> | Delete the inside of single quotes |
| <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**w**</kbd> | Delete the current word |
| <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**W**</kbd> | Delete the current WORD |
| <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**(**</kbd> OR <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**)**</kbd> | Delete the inside of round brackets |
| <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**[**</kbd> OR <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**]**</kbd> | Delete the inside of square brackets |
| <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**{**</kbd> OR <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**}**</kbd> | Delete the inside of curly brackets |
| <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**"**</kbd> | Delete around double quotes (including quotes) |
| <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**'**</kbd> | Delete around single quotes (including quotes) |
| <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**w**</kbd> | Delete a word (including surrounding whitespace) |
| <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**W**</kbd> | Delete a WORD (including surrounding whitespace) |
| <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**(**</kbd> OR <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**)**</kbd> | Delete around round brackets (including brackets) |
| <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**[**</kbd> OR <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**]**</kbd> | Delete around square brackets (including brackets) |
| <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**{**</kbd> OR <kbd>**d**</kbd> <kbd>**a**</kbd> <kbd>**}**</kbd> | Delete around curly brackets (including brackets) |
| <kbd>**d**</kbd> <kbd>**t**</kbd> <kbd>**Any key**</kbd> | Delete characters until the character |
| <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**w**</kbd> | Yank the current word |
| <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**W**</kbd> | Yank the current WORD |
| <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**"**</kbd> | Yank the inside of double quotes |
| <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**'**</kbd> | Yank the inside of single quotes |
| <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**(**</kbd> OR <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**)**</kbd> | Yank the inside of round brackets |
| <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**[**</kbd> OR <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**]**</kbd> | Yank the inside of square brackets |
| <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**{**</kbd> OR <kbd>**y**</kbd> <kbd>**i**</kbd> <kbd>**}**</kbd> | Yank the inside of curly brackets |
| <kbd>**y**</kbd> <kbd>**a**</kbd> <kbd>**w**</kbd> | Yank a word (including surrounding whitespace) |
| <kbd>**y**</kbd> <kbd>**a**</kbd> <kbd>**W**</kbd> | Yank a WORD (including surrounding whitespace) |
| <kbd>*****</kbd> | Search forwards for the word under cursor |
| <kbd>**#**</kbd> | Search backwards for the word under cursor |
| <kbd>**g**</kbd> <kbd>*****</kbd> | Search forwards for the word under cursor, also inside words |
| <kbd>**g**</kbd> <kbd>**#**</kbd> | Search backwards for the word under cursor, also inside words |
| <kbd>**f**</kbd> | Move to next any character on the current line |
| <kbd>**F**</kbd> | Move to previous any character on the current line |
| <kbd>**t**</kbd> | Move to the left of the any character on the current line |
| <kbd>**T**</kbd> | Move to the right of the back any character on the current line |
| <kbd>**;**</kbd> | Repeat last f/F/t/T |
| <kbd>**,**</kbd> | Repeat last f/F/t/T in reverse |
| <kbd>**z**</kbd> <kbd>**t**</kbd> | Scroll the screen so the cursor is at the top |
| <kbd>**z**</kbd> <kbd>**b**</kbd> | Scroll the screen so the cursor is at the bottom |
| <kbd>**z**</kbd> <kbd>**z**</kbd> | Center the screen on the cursor |
| <kbd>**z**</kbd> <kbd>**Enter**</kbd> | zt, then move to the first non-blank character |
| <kbd>**z**</kbd> <kbd>**.**</kbd> | zz, then move to the first non-blank character |
| <kbd>**z**</kbd> <kbd>**-**</kbd> | zb, then move to the first non-blank character |
| <kbd>**Z**</kbd> <kbd>**Z**</kbd> | Same as :x |
| <kbd>**Z**</kbd> <kbd>**Q**</kbd> | Same as :q! |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**w**</kbd> | Move to the next window |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**p**</kbd> | Move to the last accessed window |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**h**</kbd> | Move to the window on the left |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**j**</kbd> | Move to the window below |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**k**</kbd> | Move to the window above |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**l**</kbd> | Move to the window on the right |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**c**</kbd> | Close current window (as :close) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**q**</kbd> | Quit current window (as :q) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**o**</kbd> | Close all other windows (as :only) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**s**</kbd> | Split current window horizontally |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**v**</kbd> | Split current window vertically |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**_**</kbd> | Maximize window height |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**+**</kbd> | Increase window height |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**-**</kbd> | Decrease window height |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**>**</kbd> | Increase window width |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**<**</kbd> | Decrease window width |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**=**</kbd> | Equalize all window sizes |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**x**</kbd> | Swap window with next window |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**T**</kbd> | Move the window to a new tab page |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**n**</kbd> | Create a new empty buffer in a horizontally split window |
| <kbd>**g**</kbd> <kbd>**t**</kbd> | Go to the next tab page, or to tab page [count] |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**g**</kbd> <kbd>**t**</kbd> | Go to the next tab page, or to tab page [count] |
| <kbd>**Ctrl**</kbd> <kbd>**Page Down**</kbd> | Go to the next tab page, or to tab page [count] |
| <kbd>**g**</kbd> <kbd>**T**</kbd> | Go to the previous tab page, or [count] to the left |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**g**</kbd> <kbd>**T**</kbd> | Go to the previous tab page, or [count] to the left |
| <kbd>**Ctrl**</kbd> <kbd>**Page Up**</kbd> | Go to the previous tab page, or [count] to the left |
| <kbd>**g**</kbd> <kbd>**Tab**</kbd> | Go to the tab page last gone from |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**g**</kbd> <kbd>**Tab**</kbd> | Go to the tab page last gone from |
| <kbd>**/**</kbd> | Search forwards for a regex, PCRE style; Vim's `\<` and `\>` go around plain text, as in `\<word\>` for the whole word; anywhere else out of a `[...]` class they are an error |
| <kbd>**?**</kbd> | Search backwards, as / |
| <kbd>**\\**</kbd> <kbd>**r**</kbd> | QuickRun |
| <kbd>**Ctrl**</kbd> <kbd>**z**</kbd> | Suspend moe to the shell (resume with the shell's fg) |
| <kbd>**g**</kbd> <kbd>**a**</kbd> | Show current character info |
| <kbd>**.**</kbd> | Repeat the last normal mode command |
| <kbd>**q**</kbd> <kbd>**Any key**</kbd> | Start recording operations for Macros |
| <kbd>**q**</kbd> | Stop recoding operations |
| <kbd>**@**</kbd> <kbd>**Any key**</kbd> | Exec a macro |
| <kbd>**@**</kbd> <kbd>**:**</kbd> | Repeat the last command mode command |
| <kbd>**K**</kbd> | Hover (LSP) |
| <kbd>**g**</kbd> <kbd>**c**</kbd> | Goto Declaration (LSP) |
| <kbd>**g**</kbd> <kbd>**d**</kbd> | Goto Definition (LSP) |
| <kbd>**g**</kbd> <kbd>**y**</kbd> | Goto Type Definition (LSP) |
| <kbd>**g**</kbd> <kbd>**i**</kbd> | Goto Implementation (LSP) |
| <kbd>**g**</kbd> <kbd>**r**</kbd> | References (LSP) |
| <kbd>**g**</kbd> <kbd>**h**</kbd> | Open Call hierarchy viewer (LSP) |
| <kbd>**g**</kbd> <kbd>**H**</kbd> | Outgoing call hierarchy (LSP) |
| <kbd>**g**</kbd> <kbd>**l**</kbd> | Document Link (LSP) |
| <kbd>**g**</kbd> <kbd>**f**</kbd> | Open URI/file under cursor |
| <kbd>**Space**</kbd> <kbd>**r**</kbd> | Rename (LSP) |
| <kbd>**g**</kbd> <kbd>**L**</kbd> | Code Lens (LSP) |
| <kbd>**z**</kbd> <kbd>**o**</kbd> | Open fold |
| <kbd>**z**</kbd> <kbd>**c**</kbd> | Close fold |
| <kbd>**z**</kbd> <kbd>**a**</kbd> | Toggle fold |
| <kbd>**z**</kbd> <kbd>**O**</kbd> | Open folds recursively |
| <kbd>**z**</kbd> <kbd>**C**</kbd> | Close folds recursively |
| <kbd>**z**</kbd> <kbd>**A**</kbd> | Toggle folds recursively |
| <kbd>**z**</kbd> <kbd>**R**</kbd> | Open all folds |
| <kbd>**z**</kbd> <kbd>**M**</kbd> | Close all folds |
| <kbd>**z**</kbd> <kbd>**n**</kbd> | Open every fold (nofoldenable) |
| <kbd>**z**</kbd> <kbd>**N**</kbd> | Show the folds as they were (foldenable) |
| <kbd>**z**</kbd> <kbd>**i**</kbd> | Toggle foldenable |
| <kbd>**z**</kbd> <kbd>**r**</kbd> | Raise the fold level by count |
| <kbd>**z**</kbd> <kbd>**m**</kbd> | Lower the fold level by count |
| <kbd>**z**</kbd> <kbd>**d**</kbd> | Delete folding lines |
| <kbd>**z**</kbd> <kbd>**D**</kbd> | Delete all folding lines |
| <kbd>**Ctrl**</kbd> <kbd>**s**</kbd> | Selection Range (LSP) |
| <kbd>**Space**</kbd> <kbd>**o**</kbd> | Document Symbol (LSP) |
| <kbd>**Ctrl**</kbd> <kbd>**o**</kbd> | Jump Back (Jumplist) |
| <kbd>**Ctrl**</kbd> <kbd>**i**</kbd> | Jump Forward (Jumplist) |
| <kbd>**m**</kbd> <kbd>**a**</kbd> | Set buffer-local mark a (a-z) |
| <kbd>**'**</kbd> <kbd>**a**</kbd> | Jump to first nonblank on mark a's line |
| <kbd>**`**</kbd> <kbd>**a**</kbd> | Jump to mark a's exact position |
| <kbd>**d**</kbd> <kbd>**'**</kbd> <kbd>**a**</kbd> | Delete through mark a's line, inclusive |
| <kbd>**g**</kbd> <kbd>**m**</kbd> <kbd>**m**</kbd> | Toggle bookmark on current line |
| <kbd>**g**</kbd> <kbd>**m**</kbd> <kbd>**n**</kbd> | Jump to next bookmark |
| <kbd>**g**</kbd> <kbd>**m**</kbd> <kbd>**p**</kbd> | Jump to previous bookmark |
| <kbd>**g**</kbd> <kbd>**m**</kbd> <kbd>**c**</kbd> | Clear all bookmarks in current buffer |
<!-- AUTO-GEN:end NormalMode -->

A macro may run itself, as `@a` at the end of register `a`. It goes on until a key fails or `Ctrl-C` stops it, with the screen not redrawn meanwhile; it also stops, once it has run itself 100 times, if it queued 100 or more shell commands or LSP requests still to be answered, once 100,000 keys are still to run, counting those that were waiting before it began, or once a terminal window stops reading the keys it sends.

</details>

## Register

<details open>
  <summary>Register operations</summary>

<!-- AUTO-GEN:start Register -->
| Keys | Description |
|:---|:---|
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**y**</kbd> <kbd>**y**</kbd> | Yank a line to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**y**</kbd> <kbd>**l**</kbd> | Yank a character to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**y**</kbd> <kbd>**w**</kbd> | Yank a word to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**y**</kbd> <kbd>**}**</kbd> | Yank to the next blank line to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**y**</kbd> <kbd>**{**</kbd> | Yank to the previous blank line to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**p**</kbd> | Paste from a named register after cursor |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**P**</kbd> | Paste from a named register before cursor |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**d**</kbd> | Delete a line to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**w**</kbd> | Delete a word to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**$**</kbd> | Delete to end of line to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**0**</kbd> | Delete to beginning of line to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**G**</kbd> | Delete to end of file to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**g**</kbd> <kbd>**g**</kbd> | Delete to beginning of file to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**{**</kbd> | Delete to the previous blank line to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**}**</kbd> | Delete to the next blank line to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**i**</kbd> <kbd>**Any key**</kbd> | Delete inside to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**d**</kbd> <kbd>**h**</kbd> | Delete a character before cursor to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**c**</kbd> <kbd>**l**</kbd> OR <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**s**</kbd> | Change a character to a named register |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> <kbd>**c**</kbd> <kbd>**i**</kbd> <kbd>**Any key**</kbd> | Change inside to a named register |
| <kbd>**"**</kbd> <kbd>**_**</kbd> <kbd>**d**</kbd> <kbd>**d**</kbd> | Delete a line without keeping it in a register |
<!-- AUTO-GEN:end Register -->
 
</details>

## Visual mode

<details open>
  <summary>Visual Selection</summary>

<!-- AUTO-GEN:start VisualMode -->
| Keys | Description |
|:---|:---|
| <kbd>**d**</kbd> OR <kbd>**x**</kbd> | Delete text |
| <kbd>**D**</kbd> | Delete lines, or the block to each line's end in Visual Block |
| <kbd>**X**</kbd> | Delete lines, or the block in Visual Block |
| <kbd>**c**</kbd> | Change (delete selection and enter insert mode) |
| <kbd>**C**</kbd> | Change lines, or the block to each line's end in Visual Block |
| <kbd>**R**</kbd> | Change lines |
| <kbd>**y**</kbd> | Copy text |
| <kbd>**Y**</kbd> | Copy lines, or the block in Visual Block |
| <kbd>**p**</kbd> | Paste over the selection; the replaced text goes to the registers |
| <kbd>**P**</kbd> | Paste over the selection, keeping the registers |
| <kbd>**g**</kbd> <kbd>**p**</kbd> OR <kbd>**g**</kbd> <kbd>**P**</kbd> | Paste over the selection and leave the cursor after the pasted text (replacing the whole buffer parks on the last pasted character) |
| <kbd>**r**</kbd> | Replace character |
| <kbd>**S**</kbd> | Surround selection with character |
| <kbd>**J**</kbd> | Join lines |
| <kbd>**u**</kbd> | Convert to lowercase |
| <kbd>**U**</kbd> | Convert to uppercase |
| <kbd>**>**</kbd> | Indent |
| <kbd>**<**</kbd> | Unindent |
| <kbd>**~**</kbd> | Toggle case of character under cursor |
| <kbd>**Ctrl**</kbd> <kbd>**a**</kbd> | Increase the first number on each selected line |
| <kbd>**Ctrl**</kbd> <kbd>**x**</kbd> | Decrease the first number on each selected line |
| <kbd>**g**</kbd> <kbd>**Ctrl**</kbd> <kbd>**a**</kbd> | Increase the numbers on the selected lines by count, 2*count, ... |
| <kbd>**g**</kbd> <kbd>**Ctrl**</kbd> <kbd>**x**</kbd> | Decrease the numbers on the selected lines by count, 2*count, ... |
| <kbd>**!**</kbd> | Filter the selected lines through a shell command |
| <kbd>**:**</kbd> | Start a command on the selected lines (`:'<,'>`) |
| <kbd>**I**</kbd> | Insert character, multiple lines |
| <kbd>**z**</kbd> <kbd>**f**</kbd> | Fold selected lines |
| <kbd>**v**</kbd> | Switch to Visual mode, or end it when already in it |
| <kbd>**V**</kbd> | Switch to Visual line mode, or end it when already in it |
| <kbd>**Ctrl**</kbd> <kbd>**v**</kbd> | Switch to Visual block mode, or end it when already in it |
| <kbd>**g**</kbd> <kbd>**v**</kbd> | Exchange the selection with the previous Visual area |
| <kbd>**q**</kbd> <kbd>**Any key**</kbd> | Start recording operations for Macros |
| <kbd>**q**</kbd> | Stop recording operations |
| <kbd>**"**</kbd> <kbd>**Any key**</kbd> | Use a named register for the next command |
| <kbd>**Ctrl**</kbd> <kbd>**s**</kbd> | Selection Range (LSP) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**w**</kbd> | Move to the next window |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**p**</kbd> | Move to the last accessed window |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**h**</kbd> | Move to the window on the left |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**j**</kbd> | Move to the window below |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**k**</kbd> | Move to the window above |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**l**</kbd> | Move to the window on the right |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**c**</kbd> | Close current window (as :close) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**q**</kbd> | Quit current window (as :q) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**o**</kbd> | Close all other windows (as :only) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**s**</kbd> | Split current window horizontally |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**v**</kbd> | Split current window vertically |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**_**</kbd> | Maximize window height |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**+**</kbd> | Increase window height |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**-**</kbd> | Decrease window height |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**>**</kbd> | Increase window width |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**<**</kbd> | Decrease window width |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**=**</kbd> | Equalize all window sizes |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**x**</kbd> | Swap window with next window |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**T**</kbd> | Move the window to a new tab page |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**n**</kbd> | Create a new empty buffer in a horizontally split window |
| <kbd>**g**</kbd> <kbd>**t**</kbd> | Go to the next tab page, or to tab page [count] |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**g**</kbd> <kbd>**t**</kbd> | Go to the next tab page, or to tab page [count] |
| <kbd>**Ctrl**</kbd> <kbd>**Page Down**</kbd> | Go to the next tab page, or to tab page [count] |
| <kbd>**g**</kbd> <kbd>**T**</kbd> | Go to the previous tab page, or [count] to the left |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**g**</kbd> <kbd>**T**</kbd> | Go to the previous tab page, or [count] to the left |
| <kbd>**Ctrl**</kbd> <kbd>**Page Up**</kbd> | Go to the previous tab page, or [count] to the left |
| <kbd>**g**</kbd> <kbd>**Tab**</kbd> | Go to the tab page last gone from |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**g**</kbd> <kbd>**Tab**</kbd> | Go to the tab page last gone from |
| <kbd>**Esc**</kbd> | Go to Normal mode |
<!-- AUTO-GEN:end VisualMode -->

</details>

## Replace mode

<details open>
  <summary>Replace Text</summary>

<!-- AUTO-GEN:start ReplaceMode -->
| Keys | Description |
|:---|:---|
| <kbd>**Esc**</kbd> | Go to Normal mode |
| <kbd>**Backspace**</kbd> | Undo |
| <kbd>**Ctrl**</kbd> <kbd>**Page Down**</kbd> | Go to the next tab page and keep replacing there |
| <kbd>**Ctrl**</kbd> <kbd>**Page Up**</kbd> | Go to the previous tab page and keep replacing there |
<!-- AUTO-GEN:end ReplaceMode -->

</details>


## Insert mode

<details open>
  <summary>Insert Text</summary>

<!-- AUTO-GEN:start InsertMode -->
| Keys | Description |
|:---|:---|
| <kbd>**Ctrl**</kbd> <kbd>**e**</kbd> | Insert the character which is below the cursor |
| <kbd>**Ctrl**</kbd> <kbd>**y**</kbd> | Insert the character which is above the cursor |
| <kbd>**Ctrl**</kbd> <kbd>**i**</kbd> | Insert a Tab |
| <kbd>**Ctrl**</kbd> <kbd>**h**</kbd> OR <kbd>**Backspace**</kbd> | Delete the character before the cursor; with `autoDeleteParen`, both of adjacent matching brackets or quotes when between them |
| <kbd>**Ctrl**</kbd> <kbd>**t**</kbd> | Add an indent in current line |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> | Remove an indent in current line |
| <kbd>**Delete**</kbd> | Delete the character at the cursor, or join the next line at the end |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> | Delete the word before the cursor, stopping once where typing started, or join the line above at the start |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Delete the characters typed before the cursor, or else all before it but the auto-indent, or join the line above at the start |
| <kbd>**Ctrl**</kbd> <kbd>**r**</kbd> | Signature Help (LSP) |
| <kbd>**Ctrl**</kbd> <kbd>**o**</kbd> | Execute one Normal mode command and return to Insert mode |
| <kbd>**Ctrl**</kbd> <kbd>**Page Down**</kbd> | Go to the next tab page and keep inserting there |
| <kbd>**Ctrl**</kbd> <kbd>**Page Up**</kbd> | Go to the previous tab page and keep inserting there |
| <kbd>**Ctrl**</kbd> <kbd>**a**</kbd> | Insert the previously inserted text |
| <kbd>**Ctrl**</kbd> <kbd>**@**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**Space**</kbd> | Insert the previously inserted text and go to Normal mode |
| <kbd>**Esc**</kbd> | Go to Normal mode |
<!-- AUTO-GEN:end InsertMode -->

</details>


## Backupmanager mode

<details open>
  <summary>Backup File Manager</summary>

<!-- AUTO-GEN:start BackupManagerMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> | Go down |
| <kbd>**k**</kbd> | Go up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Go up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first line |
| <kbd>**G**</kbd> | Go to the last line |
| <kbd>**Enter**</kbd> | Open diff |
| <kbd>**R**</kbd> | Restore backup file |
| <kbd>**D**</kbd> | Delete backup file |
| <kbd>**r**</kbd> | Reload backup files |
<!-- AUTO-GEN:end BackupManagerMode -->

</details>


## Recoverymanager mode

<details open>
  <summary>Crash Recovery Manager</summary>

<!-- AUTO-GEN:start RecoveryManagerMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> | Go down |
| <kbd>**k**</kbd> | Go up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Go up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first line |
| <kbd>**G**</kbd> | Go to the last line |
| <kbd>**R**</kbd> | Restore the preserved copy |
| <kbd>**x**</kbd> | Mark the preserved copy reviewed, or not |
| <kbd>**D**</kbd> <kbd>**D**</kbd> | Discard the preserved copy |
| <kbd>**r**</kbd> | Reload the preserved copies |
<!-- AUTO-GEN:end RecoveryManagerMode -->

</details>

A file whose work a crash preserved shows `[recover]` in the status line until
every one of its copies is dealt with. Each copy is dealt with on its own:
restore it and save the buffer, or mark it reviewed in the list. Restoring one
copy settles nothing about the others, which may hold work no other copy has.
A copy whose text the file is found to hold, when it is opened, reloaded or
saved, is marked reviewed then; so is one whose file nobody opens, at startup.
Until the restored buffer is saved, the copy is still owed: undoing the restore
or closing the buffer brings the mark back, and so does the next start if this
one ends without saving. Dealt-with copies stay in the list for a while: once
every copy of a session has been dealt with, and the last of them 14 days ago,
the next start may remove the session. One holding anything it cannot account
for, such as a copy a newer version wrote, is kept until discarded. Copies with
no open file behind them are counted once at startup.


## References mode

<details open>
  <summary>References mode</summary>

<!-- AUTO-GEN:start ReferencesMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> | Go down |
| <kbd>**k**</kbd> | Go up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Go up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first line |
| <kbd>**G**</kbd> | Go to the last line |
| <kbd>**Enter**</kbd> | Jump to the destination |
| <kbd>**Esc**</kbd> | Quit References mode |
<!-- AUTO-GEN:end ReferencesMode -->

</details>

## Call Hierarchy mode

<details open>
  <summary>Call Hierarchy</summary>

<!-- AUTO-GEN:start CallHierarchyMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> | Go down |
| <kbd>**k**</kbd> | Go up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Go up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first line |
| <kbd>**G**</kbd> | Go to the last line |
| <kbd>**Enter**</kbd> | Jump to the destination |
| <kbd>**i**</kbd> | Incoming call |
| <kbd>**o**</kbd> | Outgoing call |
<!-- AUTO-GEN:end CallHierarchyMode -->

</details>

## Filer mode

<details open>
  <summary>File Manager</summary>

The filer opens on the current file's entry when the file is in the listed
directory.

<!-- AUTO-GEN:start FilerMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> | Go down |
| <kbd>**k**</kbd> | Go up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Go up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first line |
| <kbd>**G**</kbd> | Go to the last line |
| <kbd>**l**</kbd> | Enter directory or open file |
| <kbd>**i**</kbd> | Detail Information |
| <kbd>**.**</kbd> | Toggle hidden files |
| <kbd>**D**</kbd> | Delete file |
| <kbd>**v**</kbd> | Split window and open file or directory |
| <kbd>**h**</kbd> | Split window horizontally and open file |
| <kbd>**/**</kbd> | Search forward |
| <kbd>**?**</kbd> | Search backward |
| <kbd>**n**</kbd> | Repeat the last search |
| <kbd>**N**</kbd> | Repeat the last search the other way |
| <kbd>**Esc**</kbd> | Clear search highlight (press twice) |
<!-- AUTO-GEN:end FilerMode -->

</details>


## FileTree mode

<details open>
  <summary>File Tree Sidebar</summary>

Open the fileTree sidebar with `:filetree` command; the focus moves to it, and files opened from it open in the window last focused before it. If already open, it closes. Hidden files are shown when it opens; <kbd>**.**</kbd> toggles them.

<!-- AUTO-GEN:start FileTreeMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> OR <kbd>**Down**</kbd> | Move selection down |
| <kbd>**k**</kbd> OR <kbd>**Up**</kbd> | Move selection up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Move selection down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Move selection down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Move selection up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Move to first item |
| <kbd>**G**</kbd> | Move to last item |
| <kbd>**p**</kbd> | Move to parent node |
| <kbd>**Enter**</kbd> | Open file, or toggle expand/collapse directory |
| <kbd>**o**</kbd> | Open file, or expand directory |
| <kbd>**l**</kbd> | Open file, or expand directory |
| <kbd>**x**</kbd> | Collapse directory (or move to parent) |
| <kbd>**h**</kbd> | Collapse directory (or move to parent) |
| <kbd>**C**</kbd> | Change root to selected directory |
| <kbd>**u**</kbd> | Move root up one level |
| <kbd>**/**</kbd> | Start incremental search |
| <kbd>**n**</kbd> | Jump to next search match |
| <kbd>**N**</kbd> | Jump to previous search match |
| <kbd>**.**</kbd> | Toggle hidden files |
| <kbd>**R**</kbd> | Refresh tree |
| <kbd>**:**</kbd> | Enter command mode |
| <kbd>**Esc**</kbd> | Clear search highlight (press twice) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**w**</kbd> | Move to the next window |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**p**</kbd> | Move to the last accessed window |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**h**</kbd> | Move to the window on the left |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**j**</kbd> | Move to the window below |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**k**</kbd> | Move to the window above |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**l**</kbd> | Move to the window on the right |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**c**</kbd> | Close current window (as :close) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**q**</kbd> | Quit current window (as :q) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**o**</kbd> | Close all other windows (as :only) |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**s**</kbd> | Split current window horizontally |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**v**</kbd> | Split current window vertically |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**_**</kbd> | Maximize window height |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**+**</kbd> | Increase window height |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**-**</kbd> | Decrease window height |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**>**</kbd> | Increase window width |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**<**</kbd> | Decrease window width |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**=**</kbd> | Equalize all window sizes |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**x**</kbd> | Swap window with next window |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**n**</kbd> | Create a new empty buffer in a horizontally split window |
| <kbd>**g**</kbd> <kbd>**t**</kbd> | Go to the next tab page |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**g**</kbd> <kbd>**t**</kbd> | Go to the next tab page |
| <kbd>**Ctrl**</kbd> <kbd>**Page Down**</kbd> | Go to the next tab page |
| <kbd>**g**</kbd> <kbd>**T**</kbd> | Go to the previous tab page |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**g**</kbd> <kbd>**T**</kbd> | Go to the previous tab page |
| <kbd>**Ctrl**</kbd> <kbd>**Page Up**</kbd> | Go to the previous tab page |
| <kbd>**g**</kbd> <kbd>**Tab**</kbd> | Go to the tab page last gone from |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> <kbd>**g**</kbd> <kbd>**Tab**</kbd> | Go to the tab page last gone from |
<!-- AUTO-GEN:end FileTreeMode -->

</details>


## Buffer manager mode

<details open>
  <summary>Buffer Manager</summary>

Open the buffer manager with `:ls` command. Lists every open buffer, starting on
the current one, and lets you switch, close, or delete them. The number in front of each entry is the buffer
number taken by `:b number`; it stays with the buffer for its whole life, so
deleting a buffer never renumbers the others.

The tab line at the top of the screen lists every buffer the same way, by buffer
number, and marks the one the current window shows. Clicking a tab shows that
buffer in the current window, as `:b number` does; the FileTree refuses it with
`E1513`. When the tabs do not fit, the line keeps the current buffer in view and
shows how many tabs each end hides, as `<2 ` and ` 3>`. A name too long to fit
beside these counts is cut with `...`; a line too narrow for both leaves the
counts out.

With more than one tab page, their numbers are at the right end of the tab line,
the current one highlighted. Clicking a number goes to that tab page, as
`{number}gt` does. The numbers take at most half of the line; when they do not
fit, each end shows how many it hides in the same way. A narrow line gives them
more than half when the current number and those counts need it, and shows none
when even these do not fit.

Clicks in the tab line need the mouse on: `mouse = true` under `[Standard]` in
the configuration file, or `:set mouse` for the running session.

`:b #` switches to the alternate buffer: the one the window showed before the
current one. Each window has its own. A split of the same buffer takes over the
alternate of the window it was split from. After `:sp filename` or `:vs filename`
opens another buffer, that buffer is the alternate of the window split, and the
buffer split from is the alternate of the new window. A file opened in a split
from the picker does the same; an item of `buffers` leaves the alternate of the
window split as it was. Unlike in Vim, `:b #` does not reopen a deleted buffer:
once the alternate is deleted, it reports `E23: No alternate file`. Deleting the
current buffer can also leave the window without an alternate.

As in Vim, going to another buffer with `:e`, `:b`, `:bnext` and the like, or
from the buffer manager or the tab line, is a jump, and so is a bookmark chosen
in the bookmark manager or reached with `gmn` / `gmp`, as Vim's `]'`: `Ctrl-o`
comes back to where the window left, and `3 Ctrl-o` three jumps back.
`:split file` and `:new` are a jump too, in the new window. Opening a viewer
is a jump as well, in the new window for a split, so `Ctrl-o` in it goes back
first to where the window stood. The jumps within a viewer go when you leave it
or open it again over itself, and the Filer forgets them in another directory.
A terminal's jumps are in the lines Terminal-Normal shows.

When `:b name` or `:bd name` matches several buffers equally, it reports
`E93: More than one match`; use the number from `:ls` or a longer path instead.

`:bd` deletes a buffer as Vim does: the windows showing it close, but never the
last window (the FileTree does not count). The window that stays shows the
buffer most recently left in its own jump list, else the next buffer by
number, else the previous one; with no buffer left, an empty `[No Name]`.
Closing the current window moves the focus as `:q` does, while closing another
one leaves it where it is. A window where a list such as the buffer manager
covers the buffer stays open and shows the other buffer once the list closes.

<!-- AUTO-GEN:start BufferManagerMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> OR <kbd>**Down**</kbd> | Go down |
| <kbd>**k**</kbd> OR <kbd>**Up**</kbd> | Go up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Go up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first buffer |
| <kbd>**G**</kbd> | Go to the last buffer |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> | Half page down |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Half page up |
| <kbd>**Enter**</kbd> OR <kbd>**o**</kbd> | Open the selected buffer |
| <kbd>**D**</kbd> | Delete the selected buffer |
| <kbd>**/**</kbd> | Search the names forward |
| <kbd>**?**</kbd> | Search the names backward |
| <kbd>**n**</kbd> | Repeat the last search |
| <kbd>**N**</kbd> | Repeat the last search the other way |
| <kbd>**:**</kbd> | Enter command mode |
| <kbd>**q**</kbd> OR <kbd>**Esc**</kbd> | Close Buffer Manager |
<!-- AUTO-GEN:end BufferManagerMode -->

</details>


## Bookmark manager mode

<details open>
  <summary>Bookmark Manager</summary>

Open the bookmark manager with `:bookmarks` command. Lists every bookmark
across all open buffers.

<!-- AUTO-GEN:start BookmarkManagerMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> OR <kbd>**Down**</kbd> | Go down |
| <kbd>**k**</kbd> OR <kbd>**Up**</kbd> | Go up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Go up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first bookmark |
| <kbd>**G**</kbd> | Go to the last bookmark |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> | Half page down |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Half page up |
| <kbd>**Enter**</kbd> | Jump to the selected bookmark |
| <kbd>**D**</kbd> | Delete the selected bookmark |
| <kbd>**:**</kbd> | Enter command mode |
| <kbd>**q**</kbd> OR <kbd>**Esc**</kbd> | Close Bookmark Manager |
<!-- AUTO-GEN:end BookmarkManagerMode -->

</details>


## Document symbol mode

<details open>
  <summary>Document Symbol Viewer</summary>

Open the document symbol viewer with <kbd>**Space**</kbd> <kbd>**o**</kbd> in
Normal mode. Lists the symbols (functions, classes, variables, ...) reported
by the active LSP server for the current buffer.

<!-- AUTO-GEN:start DocumentSymbolMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> OR <kbd>**Down**</kbd> | Go down |
| <kbd>**k**</kbd> OR <kbd>**Up**</kbd> | Go up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Go up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first symbol |
| <kbd>**G**</kbd> | Go to the last symbol |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> | Half page down |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Half page up |
| <kbd>**Enter**</kbd> | Jump to the selected symbol |
| <kbd>**:**</kbd> | Enter command mode |
| <kbd>**q**</kbd> OR <kbd>**Esc**</kbd> | Close Document Symbol viewer |
<!-- AUTO-GEN:end DocumentSymbolMode -->

</details>


## Log viewer mode

<details open>
  <summary>Log Viewer</summary>

Open the log viewer with `:log` (editor log) or `:lsplog` (LSP log). The
viewer renders the log as a read-only buffer and supports the usual Vim-style
motions and searches.

<!-- AUTO-GEN:start LogViewerMode -->
| Keys | Description |
|:---|:---|
| <kbd>**h**</kbd> OR <kbd>**Left**</kbd> | Go left |
| <kbd>**j**</kbd> OR <kbd>**Down**</kbd> | Go down |
| <kbd>**k**</kbd> OR <kbd>**Up**</kbd> | Go up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Go down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Go up |
| <kbd>**Backspace**</kbd> | Go left, or to the end of the previous line |
| <kbd>**Ctrl**</kbd> <kbd>**h**</kbd> | Same as Backspace |
| <kbd>**l**</kbd> OR <kbd>**Right**</kbd> | Go right |
| <kbd>**0**</kbd> OR <kbd>**Home**</kbd> | Go to the first character of the line |
| <kbd>**$**</kbd> OR <kbd>**End**</kbd> | Go to the end of the line |
| <kbd>**w**</kbd> | Go forwards to the start of a word |
| <kbd>**b**</kbd> | Go backwards to the start of a word |
| <kbd>**e**</kbd> | Go forwards to the end of a word |
| <kbd>**{**</kbd> | Go to the previous blank line |
| <kbd>**}**</kbd> | Go to the next blank line |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first line |
| <kbd>**G**</kbd> | Go to the last line |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> | Half page down |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Half page up |
| <kbd>**Ctrl**</kbd> <kbd>**f**</kbd> | Page down |
| <kbd>**Ctrl**</kbd> <kbd>**b**</kbd> | Page up |
| <kbd>**/**</kbd> | Search forwards |
| <kbd>**?**</kbd> | Search backwards |
| <kbd>**n**</kbd> | Repeat the last search |
| <kbd>**N**</kbd> | Repeat the last search the other way |
| <kbd>*****</kbd> | Search forwards for the word under cursor |
| <kbd>**#**</kbd> | Search backwards for the word under cursor |
| <kbd>**v**</kbd> | Start character-wise Visual selection |
| <kbd>**V**</kbd> | Start line-wise Visual selection |
| <kbd>**Ctrl**</kbd> <kbd>**v**</kbd> | Start block-wise Visual selection |
| <kbd>**r**</kbd> | Refresh log content |
| <kbd>**:**</kbd> | Enter command mode |
| <kbd>**q**</kbd> | Close Log Viewer |
<!-- AUTO-GEN:end LogViewerMode -->

</details>


## Recent file mode

<details open>
  <summary>Recent File Selector</summary>

Open the recent file selector with `:recent` (Linux only). Lists the files
recorded by the desktop `recently-used.xbel` database.

<!-- AUTO-GEN:start RecentFileMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> OR <kbd>**Down**</kbd> | Move selection down |
| <kbd>**k**</kbd> OR <kbd>**Up**</kbd> | Move selection up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Move selection down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Move selection down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Move selection up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Move to the first file |
| <kbd>**G**</kbd> | Move to the last file |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> | Half page down |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Half page up |
| <kbd>**Enter**</kbd> | Open the selected file |
| <kbd>**:**</kbd> | Enter command mode |
<!-- AUTO-GEN:end RecentFileMode -->

</details>


## Debug mode

<details open>
  <summary>Debug Viewer</summary>

Open the debug viewer with `:debug`. Shows internal editor state for
troubleshooting; the viewer is read-only.

<!-- AUTO-GEN:start DebugMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> OR <kbd>**Down**</kbd> | Scroll down |
| <kbd>**k**</kbd> OR <kbd>**Up**</kbd> | Scroll up |
| <kbd>**g**</kbd> OR <kbd>**Home**</kbd> | Go to top |
| <kbd>**G**</kbd> OR <kbd>**End**</kbd> | Go to bottom |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> OR <kbd>**Page Down**</kbd> | Page down |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> OR <kbd>**Page Up**</kbd> | Page up |
| <kbd>**q**</kbd> | Close the debug viewer |
| <kbd>**:**</kbd> | Enter command mode |
<!-- AUTO-GEN:end DebugMode -->

</details>


## Terminal mode

<details open>
  <summary>Built-in Terminal Emulator</summary>

### Terminal-Input sub-mode (default)

All keystrokes are forwarded to the running shell/command.

<!-- AUTO-GEN:start TerminalInput -->
| Keys | Description |
|:---|:---|
| <kbd>**Ctrl**</kbd> <kbd>**\\**</kbd> <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Switch to Terminal-Normal sub-mode |
| <kbd>**Ctrl**</kbd> <kbd>**\\**</kbd> <kbd>**Ctrl**</kbd> <kbd>**\\**</kbd> | Send one quit character to the program |
<!-- AUTO-GEN:end TerminalInput -->

### Terminal-Normal sub-mode

<!-- AUTO-GEN:start TerminalNormal -->
| Keys | Description |
|:---|:---|
| <kbd>**i**</kbd> | Return to Terminal-Input sub-mode |
| <kbd>**a**</kbd> | Return to Terminal-Input sub-mode |
| <kbd>**I**</kbd> | Return to Terminal-Input sub-mode |
| <kbd>**A**</kbd> | Return to Terminal-Input sub-mode |
| <kbd>**q**</kbd> | Close the tab after the program exited |
| <kbd>**:**</kbd> | Enter command mode |
<!-- AUTO-GEN:end TerminalNormal -->

</details>

## Configuration mode

<details open>
  <summary>Configuration mode</summary>

Open the configuration viewer with `:config`. Lets you browse and edit the
current settings interactively; press <kbd>**Enter**</kbd> (or
<kbd>**l**</kbd> / <kbd>**Space**</kbd>) on the selected row to toggle a
bool, open the enum popup, or start editing an int/float/string/color.

`:w` saves the settings to `moerc.toml`. Settings changed in the file since moe
read it, such as by an editor or another moe, are kept unless you changed the
same ones, a list counting as one setting; without `liveReloadOfConf` they take
effect at the next start. A file rewritten loses its comments. A file that does
not parse is left alone. `:wq`, `:x` and `:putconfigfile` save the same way. With
a `!`, each of them writes the settings in use without looking at the file.

<!-- AUTO-GEN:start ConfigMode -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> OR <kbd>**Down**</kbd> | Move selection down |
| <kbd>**k**</kbd> OR <kbd>**Up**</kbd> | Move selection up |
| <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Move selection down |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Move selection down |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Move selection up |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Go to the first item |
| <kbd>**G**</kbd> | Go to the last item |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> | Half page down |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Half page up |
| <kbd>**Enter**</kbd> | Toggle bool, open enum popup, or start editing int/float/string/color |
| <kbd>**l**</kbd> OR <kbd>**Space**</kbd> | Same as Enter |
| <kbd>**Right**</kbd> | Cycle enum forward, increment int/float, or toggle bool |
| <kbd>**Left**</kbd> | Cycle enum backward, or decrement int/float |
| <kbd>**h**</kbd> | Cycle enum backward, or decrement int/float |
| <kbd>**/**</kbd> | Search forwards |
| <kbd>**?**</kbd> | Search backwards |
| <kbd>**n**</kbd> | Repeat the last search |
| <kbd>**N**</kbd> | Repeat the last search the other way |
| <kbd>**:**</kbd> | Enter command mode |
| <kbd>**Esc**</kbd> | Clear search highlight (press twice) |
<!-- AUTO-GEN:end ConfigMode -->

</details>

## Command mode

<details open>
  <summary>Command mode</summary>

<!-- AUTO-GEN:start CommandMode -->
| Command | Description |
|:---|:---|
| `number` | Jump to line number; e.g. `:10` |
| `$` or `.` or `'a` or `+N` or `-N` | Jump to an address: `$` last line, `.` current line, `'a` mark (`a` to `z`), `'<` / `'>` first / last selected line, `+N` / `-N` relative; e.g. `:.+3` |
| `! shell command` | Shell command execution |
| `1,10!command` | Replace the lines in range with what `command` makes of them; either side may be an address, e.g. `:%!sort` or `:'<,'>!sort` |
| `bg` | Suspend moe to the shell (resume with the shell's fg) |
| `man arguments` | Show the given UNIX manual page, if available; e.g. `:man man` |
| `e filename` | Open file |
| `e` | Reload current file (error if unsaved changes) |
| `e!` | Force reload current file (discard unsaved changes) |
| `e! filename` | Open file (discard unsaved changes) |
| `saveas filename` | Write to filename and edit it |
| `saveas! filename` | Write to filename even if it exists, and edit it |
| `w filename` | Write a copy to filename; a buffer without a name takes it |
| `ene` | Create a new empty buffer |
| `new` | Create a new empty buffer in a horizontally split window |
| `vnew` | Create a new empty buffer in a vertically split window |
| `undo` | Undo the last change |
| `redo` | Redo the last undone change |
| `delete` | Delete current line and copy to register |
| `ls` | Display all buffers |
| `b {number\|name\|#}` | Switch to buffer |
| `bprev` | Show the previous buffer in this window |
| `bnext` | Show the next buffer in this window |
| `bfirst` | Show the first buffer in this window |
| `blast` | Show the last buffer in this window |
| `bd [number\|name\|#]` | Delete buffer |
| `bd! [number\|name\|#]` | Delete buffer, discarding unsaved changes or ending its job |
| `vs` | Vertical split window |
| `vs filename` | Open in a vertical split window |
| `sp` | Horizontal split window |
| `sp filename` | Open in a horizontal split window |
| `clo[se]` | Close current window |
| `only` | Close all other windows |
| `tabnew` | Open a new tab page |
| `tabnew filename` | Open a file in a new tab page |
| `tabnext` | Go to the next tab page |
| `tabnext {number\|+N\|-N\|$\|#}` | Go to a tab page by number, N to the right or left, the last, or the one last gone from |
| `tabprevious` | Go to the previous tab page |
| `tabprevious N` | Go N tab pages to the left |
| `tabfirst` | Go to the first tab page |
| `tablast` | Go to the last tab page |
| `tabclose` | Close the tab page |
| `tabclose {number\|+N\|-N\|$\|#}` | Close another tab page, named as for `tabnext` |
| `tabonly` | Close all other tab pages |
| `tabonly {number\|+N\|-N\|$\|#}` | Close all tab pages but the one named as for `tabnext` |
| `tabmove` | Move the tab page |
| `tabmove {number\|+N\|-N\|$\|#}` | Move the tab page after the one numbered (0 for first), N to the right or left, last, or after the one last gone from |
| `tabs` | List the tab pages and their windows |
| `theme themeName` | Change color theme; e.g. `theme default` |
| `theme` | Show the current color theme |
| `sy[ntax] on\|off` | Turn syntax highlighting on (or `enable`) or off everywhere |
| `noh[lsearch]` | Hide search highlights until the next search |
| `stripwhitespace` | Delete trailing spaces |
| `%s/keyword1/keyword2/` | Replace regex matches as `/` finds them (PCRE style: `(...)` is a group, which `\1` puts back, and Vim's `\(` is a literal `(`; Vim's `\<` and `\>` work around plain text, as in `\<word\>`, and are an error elsewhere out of a `[...]` class), case as in a search or by flag `i`/`I` (normal mode only); a :s that can run makes keyword1 the last search, and an empty keyword1 reuses that search as it matched (a regex after `/`, whole words after `*`), also from the previous session (E35 without one); `\r` in keyword2 breaks the line and `\n` puts a NUL, as in Vim; the cursor lands on the last line changed; flag `n` only counts the matches, `e` makes finding nothing no error, and `c` is refused |
| `%d` | Delete all lines and copy to register |
| `1,10d` | Delete lines in range and copy to register; either side may be an address, e.g. `:.,$d` |
| `set {option}!` or `set inv{option}` | Toggle a boolean option |
| `set {option}?` | Show an option's value, as `set {option}` alone does for a value option |
| `set number` or `set nonumber` | Show/hide line numbers (alias: `nu`, `nonu`) |
| `set relativenumber` or `set norelativenumber` | Show/hide relative line numbers (alias: `rnu`, `nornu`) |
| `set cursorline` or `set nocursorline` | Highlight the current line, except in Visual mode (alias: `cul`, `nocul`) |
| `set cursorcolumn` or `set nocursorcolumn` | Highlight the current column (alias: `cuc`, `nocuc`) |
| `set statusline` or `set nostatusline` | Show/hide status line (alias: `stl`, `nostl`) |
| `set syntax` or `set nosyntax` | Enable/disable syntax highlighting; `set syntax={language}` highlights the current buffer as that language, e.g. `set syntax=java`, and `set syntax=off` (or `none`) highlights it as nothing and `set syntax=on` turns highlighting on with its file type (alias: `syn`, `nosyn`) |
| `set indentationlines` or `set noindentationlines` | Enable/disable indentation guide lines (alias: `indl`, `noindl`) |
| `set autoindent` or `set noautoindent` | Enable/disable auto indent (alias: `ai`, `noai`) |
| `set autocloseparen` or `set noautocloseparen` | Enable/disable auto close paren (alias: `acp`, `noacp`) |
| `set autodeleteparen` or `set noautodeleteparen` | Enable/disable deleting bracket/quote pairs (alias: `adp`, `noadp`) |
| `set clipboard` or `set noclipboard` | Enable/disable system clipboard (alias: `cb`, `nocb`) |
| `set smoothscroll` or `set nosmoothscroll` | Enable/disable smooth scroll (alias: `sms`, `nosms`) |
| `set livereload` or `set nolivereload` | Enable/disable live reload of config (alias: `lr`, `nolr`) |
| `set icon` or `set noicon` | Show/hide icons in filer mode (alias: `icons`, `noicons`) |
| `set highlightcurrentline` or `set nohighlightcurrentline` | Highlight the current line, except in Visual mode (alias: `hcl`, `nohcl`) |
| `set highlightcurrentword` or `set nohighlightcurrentword` | Highlight other uses of the current word (alias: `hcw`, `nohcw`) |
| `set highlightfullspace` or `set nohighlightfullspace` | Highlight full width space (alias: `hfs`, `nohfs`) |
| `set highlightparen` or `set nohighlightparen` | Highlight matching paren (alias: `hp`, `nohp`) |
| `set highlightfindchar` or `set nohighlightfindchar` | Highlight f/F/t/T matches (alias: `hfc`, `nohfc`) |
| `set highlightcolorcode` or `set nohighlightcolorcode` | Highlight inline color codes (`#RRGGBB`, `#RGB`) with their actual color (alias: `hcc`, `nohcc`) |
| `set highlightgitconflict` or `set nohighlightgitconflict` | Highlight git merge conflict blocks (`<<<<<<<` / `=======` / `>>>>>>>`) (alias: `hgc`, `nohgc`) |
| `set highlightgitconflicttwocolor` or `set nohighlightgitconflicttwocolor` | Use two-color (ours/theirs) conflict scheme; disable for single-color fallback (alias: `hgctc`, `nohgctc`) |
| `set highlighturi` or `set nohighlighturi` | Underline URIs (alias: `hu`, `nohu`) |
| `set highlightyank` or `set nohighlightyank` | Highlight yanked text for a moment (alias: `hy`, `nohy`) |
| `set multistatusline` or `set nomultistatusline` | Enable/disable multiple status line (alias: `msl`, `nomsl`) |
| `set ignorecase` or `set noignorecase` | Enable/disable ignorecase (alias: `ic`, `noic`) |
| `set smartcase` or `set nosmartcase` | Enable/disable smartcase (alias: `scs`, `noscs`) |
| `set incsearch` or `set noincsearch` | Enable/disable incremental search (alias: `is`, `nois`) |
| `set hlsearch` or `set nohlsearch` | Enable/disable search highlighting (alias: `hls`, `nohls`) |
| `set buildonsave` or `set nobuildonsave` | Enable/disable build on save (alias: `bos`, `nobos`) |
| `set showgitinactive` or `set noshowgitinactive` | Show/hide git branch in inactive window (alias: `sgi`, `nosgi`) |
| `set wrap` or `set nowrap` | Enable/disable line wrap |
| `set expandtab` or `set noexpandtab` | Enable/disable expand tab to spaces (alias: `et`, `noet`) |
| `set scrollbar` or `set noscrollbar` | Enable/disable scrollbar |
| `set foldenable` or `set nofoldenable` | Show folds closed or every fold open (alias: `fen`, `nofen`) |
| `set splitright` or `set nosplitright` | Open vertical splits right of the window, or left with nosplitright (alias: `spr`, `nospr`) |
| `set splitbelow` or `set nosplitbelow` | Open horizontal splits below the window, or above with nosplitbelow (alias: `sb`, `nosb`) |
| `set mouse` or `set nomouse` | Enable/disable the mouse; `set mouse=a` and `set mouse=` do the same, and Vim's other mode flags (e.g. `set mouse=nv`) also enable it in every mode |
| `set undofile` or `set noundofile` | Keep the undo history of files in undo files, or not, for every buffer (alias: `udf`, `noudf`) |
| `set scrollbarwidth=number` | Change scrollbar width (0 = hidden); e.g. `set scrollbarwidth=1` |
| `set tabstop=number` | Change tab stop width; e.g. `set tabstop=4` (alias: `ts`) |
| `set shiftwidth=number` | Change indent width; e.g. `set shiftwidth=4` (alias: `sw`) |
| `set softtabstop=number` | Change soft tab stop width; e.g. `set softtabstop=4` (alias: `sts`) |
| `set scrollfriction=number` | Change smooth scroll friction; e.g. `set scrollfriction=80.0` (alias: `sfr`) |
| `set scrollairdrag=number` | Change smooth scroll air drag; e.g. `set scrollairdrag=2.0` (alias: `sad`) |
| `set foldmethod=manual` or `set foldmethod=indent` | Change how folds are made: `manual` (by hand, `zf`) or `indent` (from the indent) (alias: `fdm`) |
| `build` | Build the current buffer |
| `jobs` | List the external commands running or queued |
| `jobs!` | Stop every external command running or queued |
| `lspfold` | LSP Folding Range |
| `lspformat` | LSP Document Formatting |
| `log` | Open a log viewer for editor log |
| `lsplog` | Open a log viewer for LSP log |
| `lsprestart` | Restart the current LSP server |
| `lspcallhierarchyincoming` | Show incoming calls (callers) at cursor |
| `lspcallhierarchyoutgoing` | Show outgoing calls (callees) at cursor |
| `help` | Open this help |
| `putconfigfile` | Write the settings to the configuration file |
| `putconfigfile!` | Write the settings to the configuration file, dropping what changed in it outside |
| `moerc` | Open the configuration file (moerc.toml) for editing |
| `quickrun` | Quick run |
| `recent` | Open recent file selection mode (Only supported on Linux) |
| `backup` | Open backup file manager |
| `recover` | Open crash recovery manager |
| `recover!` | List every preserved copy, not only the current file's |
| `config` | Open configuration mode |
| `debug` | Open debug mode |
| `filer` | Open file explorer |
| `filer path` | Open file explorer at specified path (a file opens its parent directory) |
| `filetree` | Toggle FileTree sidebar |
| `filetree path` | Toggle FileTree sidebar with specified root path |
| `picker source` | Pick from a list filtered as you type; e.g. `picker files` |
| `picker source -- query` | Pick, the query starting as `query`; e.g. `picker oldfiles -- src` |
| `picker grep_string visual` | Pick from the lines holding the last Visual text |
| `picker live_grep -- regex` | Pick from the lines matching `regex`, searched again as it is typed |
| `picker` | Pick a source to pick from |
| `picker resume` | Go back to the last picker as it was left |
| `cd path` | Change the current directory |
| `cd` | Change the current directory to home |
| `cd -` | Change to the previous directory |
| `pw[d]` | Show the current directory |
| `jump` | Open Jump list viewer |
| `terminal` | Open terminal emulator (default shell) |
| `terminal command` | Run command in terminal emulator |
| `changes` | Show Change list |
| `registers [{names}]` | Show the registers |
| `display [{names}]` | Show the registers |
| `bookmarks` | Show bookmark list |
| `ve[rsion]` | Show version information |
| `conflictnext` | Jump to next git merge conflict block |
| `conflictprev` | Jump to previous git merge conflict block |
<!-- AUTO-GEN:end CommandMode -->

`set tabstop`, `set shiftwidth`, `set softtabstop` and `set expandtab` change the current buffer and the default for buffers without a value of their own. In the buffer they win over `.editorconfig`, the indent recommended for the file type, the configuration file and the Config view, also when those change later, until `:e` or `:e!` rereads the file, or a `:q!` discards the buffer's changes. The buffer then goes back to `.editorconfig`, or else to the file type's indent, or else to the current default, which `set` has changed too. A reload because another program changed the file keeps them.

`bnext`, `bprev`, `bfirst` and `blast` show, in the active window, the next, previous, lowest-numbered and highest-numbered buffer of the list, as Vim does. `bnext` and `bprev` wrap around, and reach every buffer `:ls` lists, also those no window shows (for example after `:q` closed their window). In the FileTree they are refused with E1513, as in a Vim window with 'winfixbuf'.

Closing a window keeps its buffer in the list. `:q!` (and `ZQ`) is the exception, as in Vim: changes in a buffer no other window shows are discarded with the window, a file being read back from disk and a buffer with no file removed, and a Terminal job the window shows ends. `:close` (and `Ctrl-w c`) never quits: the last window stays, with E444, except in Config, where it leaves the viewer as `:q` does. On the last window, `:q`, `:q!`, `Ctrl-w q`, `:wq`, `:wq!`, `:x`, `:x!` and `ZZ` do not quit while another buffer has changes or a Terminal job still runs: the window goes to the first of them, as Vim does (the window's own buffers, then those other windows show, then the rest by buffer number; `:q!` skips the changes the window itself holds). `:wq`, `:x` and `ZZ` have written first, and `:q!` gives up what the window held as on any other close.

</details>

### Editing the command line

<!-- AUTO-GEN:start CommandLineEditingIntro -->
The `:` command line, the `/` and `?` search prompts and the LSP rename
prompt take these keys. Completion is only on the `:` line, and the rename
prompt has no history yet.
<!-- AUTO-GEN:end CommandLineEditingIntro -->

<details open>
  <summary>Command-line editing keys</summary>

<!-- AUTO-GEN:start CommandLineEditing -->
| Keys | Description |
|:---|:---|
| <kbd>**Enter**</kbd> | Run the line; with a `:` completion selected, take it, and when that is a command Enter does not run without an argument, put a space and show the argument's completions |
| <kbd>**Esc**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**c**</kbd> | Leave without running the line; an Esc a mapping or a register puts in runs it |
| <kbd>**Left**</kbd> | Move the cursor one character left |
| <kbd>**Right**</kbd> | Move the cursor one character right |
| <kbd>**Shift**</kbd> <kbd>**Left**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**Left**</kbd> | Move the cursor left to just after a space |
| <kbd>**Shift**</kbd> <kbd>**Right**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**Right**</kbd> | Move the cursor right to a space or the end |
| <kbd>**Home**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**b**</kbd> | Move the cursor to the start |
| <kbd>**End**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**e**</kbd> | Move the cursor to the end |
| <kbd>**Ctrl**</kbd> <kbd>**h**</kbd> OR <kbd>**Backspace**</kbd> | Delete the character before the cursor; on an empty `:`, `/` or `?` line, leave it |
| <kbd>**Delete**</kbd> | Delete the character under the cursor, or the one before it at the end; on an empty `:`, `/` or `?` line, leave it |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Delete all the text before the cursor |
| <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> | Delete the word before the cursor |
| <kbd>**Ctrl**</kbd> <kbd>**r**</kbd> <kbd>**Any key**</kbd> | Insert a register as if typed, with what would end the line as it is: a letter or a digit, `"`, `-`, `*`, `+`, `_`, `%` for the file name, `/` for the last search, `:` for the last command line or `.` for the last inserted text |
| <kbd>**Ctrl**</kbd> <kbd>**r**</kbd> <kbd>**Ctrl**</kbd> <kbd>**r**</kbd> <kbd>**Any key**</kbd> | Insert a register, or what the keys below take, literally; Ctrl-r Ctrl-o is the same |
| <kbd>**Ctrl**</kbd> <kbd>**r**</kbd> <kbd>**Ctrl**</kbd> <kbd>**w**</kbd> | Insert the word under the cursor; with incsearch, at the match and without what was typed of it |
| <kbd>**Ctrl**</kbd> <kbd>**r**</kbd> <kbd>**Ctrl**</kbd> <kbd>**a**</kbd> | Insert the WORD under the cursor |
| <kbd>**Ctrl**</kbd> <kbd>**r**</kbd> <kbd>**Ctrl**</kbd> <kbd>**l**</kbd> | Insert the line under the cursor |
| <kbd>**Ctrl**</kbd> <kbd>**v**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**q**</kbd> | Insert the next key as it is, or a character by its code: up to 3 decimal digits, `o` and 3 octal ones, `x` and 2 hex ones, `u` and 4 or `U` and 8 |
| <kbd>**Up**</kbd> | Recall an older history entry that starts with the text before the cursor |
| <kbd>**Down**</kbd> | Recall a newer history entry that starts with the same text, or that text after the newest |
| <kbd>**Shift**</kbd> <kbd>**Up**</kbd> | Recall the next older history entry |
| <kbd>**Page Up**</kbd> | Select the previous page of completions, or recall the next older history entry |
| <kbd>**Shift**</kbd> <kbd>**Down**</kbd> | Recall the next newer history entry |
| <kbd>**Page Down**</kbd> | Select the next page of completions, or recall the next newer history entry |
| <kbd>**Tab**</kbd> | On the `:` line, complete the command name or argument, or select the next completion |
| <kbd>**Shift**</kbd> <kbd>**Tab**</kbd> | On the `:` line, select the previous completion |
| <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Select the next completion, or recall the next newer history entry |
| <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Select the previous completion, or recall the next older history entry |
<!-- AUTO-GEN:end CommandLineEditing -->

</details>

### Picker

<!-- AUTO-GEN:start PickerIntro -->
`:picker` lists what a source has, the best match of the query first, as Vim's
fuzzy matching ranks it: `files` the files under the working directory, as rg
lists them (ignore files honored, hidden files passed over; closing the picker
stops the listing, so a resume has the files found by then), `buffers` the
buffers, `oldfiles` the files edited before that are still there, `grep_string`
the lines of those files holding the word under the cursor, or with `visual` the
last Visual text on one line, as it is ('ignorecase' alone decides the case), by
file and line. In Visual mode, map it, as `"Space g" = "picker grep_string
visual"` under `[KeyMapping.VisualAll]`: `:picker` takes no range, so the
`'<,'>` that `:` puts there is refused. `live_grep` searches those files for the
regex typed, again as each key changes it, from its first character on, and
lists the hits by file and line, matched by no query, the first match in each
that is not blank lit, though maybe none in a long line. The regex is
Oniguruma's, not that of `/`, though `\<` and `\>` bound a word as in Vim, and
'ignorecase' and 'smartcase' decide the case as for `/`. Until the hits of the
regex typed come, Enter beeps rather than open an earlier regex's hit. One in
error leaves the earlier hits listed and says why. Beside the list, or under it
on a narrow screen, the selected item's file shows: its buffer as it is, or the
start of the file once the selection rests on it, a hit's line in the middle.
For `grep_string` and `live_grep` it lights the matches of the search listed, in
place of those of 'hlsearch', and for no source the uses of the word under the
cursor. Hits are of the files as saved, so in a buffer that differs from its
file a hit's line may have moved, as the preview's title then says. With
`[Picker] preview = false` none shows, nor on a screen too small for it, and
Shift-Down and Shift-Up then recall the query history as on the command line.
With `[Picker] fuzzy = false` each word of the query matches only unbroken and
the list keeps the source's order. With
`[Picker] sortOrder = "descending"` the best item is on the list's bottom row
and the rest go up from it; the keys still move down and up the screen. With
`[Picker] showHiddenFiles = true` `files` lists hidden files too, `.git`
included, and with `[Picker] showIgnoredFiles = true` ignored files too, as `rg
--no-ignore` does: a hidden file a `!` rule brought back then goes unless hidden
files are listed too. With `[Picker] ignore = ["build/", "*.min.js"]` those
globs, in rg's `--glob` format, leave matching files and directories out of
`files`, `grep_string` and `live_grep`; they win over `showHiddenFiles` and
`showIgnoredFiles`, and a glob starting with `!` is refused (write `\!` for a
name starting with `!`; in TOML, write `"\\!name"` or `'\!name'`).
`grep_string` and `live_grep` search the files `files`
lists. Each may list many more files, and hits in them, with `.git`, `.cache` or
`node_modules` and the like. With `[Picker] followSymlinks = true` `files` lists
a link to a file under the link's own path and the files under a link to a
directory, but not a link to a directory it is in or to one above the working
directory, as `..` at the top: the message log tells of each it passed over.
`files`, `grep_string` and `live_grep` list all there are, with no limit, and
hold them until another picker opens: a large tree, such as the home directory,
or a common word takes memory for each. A resume keeps the files listed before
the options changed, and a `live_grep` resumed searches with the options it
opened with. The query is edited as the command line is, but for these keys, or
in Normal mode, which Esc goes to. Command-line mappings (`cmap`) apply to the
query, and none in its Normal mode, which is for going through the list: it has
no motions but these, no operators but `dd` and `cc`, and no counts.
<!-- AUTO-GEN:end PickerIntro -->

<details open>
  <summary>Picker keys</summary>

<!-- AUTO-GEN:start Picker -->
| Keys | Description |
|:---|:---|
| <kbd>**Enter**</kbd> | Open the selected item |
| <kbd>**Ctrl**</kbd> <kbd>**v**</kbd> | Open the selected item in a vertical split |
| <kbd>**Ctrl**</kbd> <kbd>**x**</kbd> | Open the selected item in a split |
| <kbd>**Down**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**n**</kbd> | Select the item below, the top one from the bottom |
| <kbd>**Up**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**p**</kbd> | Select the item above, the bottom one from the top |
| <kbd>**Page Down**</kbd> | Select the item a page down |
| <kbd>**Page Up**</kbd> | Select the item a page up |
| <kbd>**Shift**</kbd> <kbd>**Down**</kbd> | Scroll the preview down half its height, with none shown recall a newer query |
| <kbd>**Shift**</kbd> <kbd>**Up**</kbd> | Scroll the preview up half its height, with none shown recall an older query |
| <kbd>**Ctrl**</kbd> <kbd>**Up**</kbd> | Recall an older query that starts with the text before the cursor, in Normal mode the whole query |
| <kbd>**Ctrl**</kbd> <kbd>**Down**</kbd> | Recall a newer query that starts with the same text, or that text after the newest |
| <kbd>**Ctrl**</kbd> <kbd>**q**</kbd> | Insert the next key as it is, or a character by its code |
| <kbd>**Esc**</kbd> | Go to Normal mode |
| <kbd>**Ctrl**</kbd> <kbd>**c**</kbd> | Close the picker |
<!-- AUTO-GEN:end Picker -->

</details>

<details open>
  <summary>Picker Normal mode keys</summary>

<!-- AUTO-GEN:start PickerNormal -->
| Keys | Description |
|:---|:---|
| <kbd>**j**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**j**</kbd> | Select the item below, the top one from the bottom |
| <kbd>**k**</kbd> | Select the item above, the bottom one from the top |
| <kbd>**g**</kbd> <kbd>**g**</kbd> | Select the item on the top row |
| <kbd>**G**</kbd> | Select the item on the bottom row |
| <kbd>**Ctrl**</kbd> <kbd>**d**</kbd> | Select the item half a page down |
| <kbd>**Ctrl**</kbd> <kbd>**u**</kbd> | Select the item half a page up |
| <kbd>**Ctrl**</kbd> <kbd>**f**</kbd> | Select the item a page down |
| <kbd>**Ctrl**</kbd> <kbd>**b**</kbd> | Select the item a page up |
| <kbd>**h**</kbd> OR <kbd>**Left**</kbd> OR <kbd>**Backspace**</kbd> | Move the cursor left |
| <kbd>**l**</kbd> OR <kbd>**Right**</kbd> OR <kbd>**Space**</kbd> | Move the cursor right |
| <kbd>**0**</kbd> OR <kbd>**Home**</kbd> | Move the cursor to the start |
| <kbd>**$**</kbd> OR <kbd>**End**</kbd> | Move the cursor to the end |
| <kbd>**i**</kbd> | Type before the cursor |
| <kbd>**a**</kbd> | Type after the cursor |
| <kbd>**I**</kbd> | Type before the first non-blank |
| <kbd>**A**</kbd> | Type at the end |
| <kbd>**x**</kbd> OR <kbd>**Delete**</kbd> | Delete the character under the cursor |
| <kbd>**d**</kbd> <kbd>**d**</kbd> | Delete the whole query |
| <kbd>**c**</kbd> <kbd>**c**</kbd> OR <kbd>**S**</kbd> | Delete the whole query, then type |
| <kbd>**Esc**</kbd> | End a pending d, c or g, or else close the picker |
| <kbd>**q**</kbd> OR <kbd>**Ctrl**</kbd> <kbd>**c**</kbd> | Close the picker |
<!-- AUTO-GEN:end PickerNormal -->

</details>

### Runtime Key Mapping

<details open>
  <summary>Runtime key mapping commands</summary>

Map, unmap, and clear runtime key mappings. The `:map`-family commands expand the
right-hand side recursively (a remapped key on the RHS is itself re-expanded,
except the first key of an RHS that starts with the LHS, so `:nmap a ab` is not
recursive, as in Vim), while the `:noremap`-family commands map keys verbatim
(non-recursive). Unmapping with `:unmap` or clearing with `:mapclear` restores
the built-in default for the affected keys.
Mappings are session-only and not persisted across restarts.
For persistent key mappings, use the `[KeyMapping]` section in `moerc.toml`. See [configfile.md](configfile.md#keymapping-table).

<!-- AUTO-GEN:start RuntimeKeyMap -->
| Command | Description |
|:---|:---|
| `nmap {lhs} {rhs}` | Map keys (Normal mode) |
| `nmap` | List all Normal mode mappings |
| `imap {lhs} {rhs}` | Map keys (Insert mode) |
| `imap` | List all Insert mode mappings |
| `vmap {lhs} {rhs}` | Map keys (Visual modes) |
| `vmap` | List all Visual mode mappings |
| `rmap {lhs} {rhs}` | Map keys (Replace mode) |
| `rmap` | List all Replace mode mappings |
| `cmap {lhs} {rhs}` | Map keys (Command mode) |
| `cmap` | List all Command mode mappings |
| `map {lhs} {rhs}` | Map keys (all modes) |
| `map` | List all mode mappings |
| `nunmap {lhs}` | Unmap keys (Normal mode) |
| `iunmap {lhs}` | Unmap keys (Insert mode) |
| `vunmap {lhs}` | Unmap keys (Visual modes) |
| `runmap {lhs}` | Unmap keys (Replace mode) |
| `cunmap {lhs}` | Unmap keys (Command mode) |
| `unmap {lhs}` | Unmap keys (all modes) |
| `nmapclear` | Clear mappings (Normal mode) |
| `imapclear` | Clear mappings (Insert mode) |
| `vmapclear` | Clear mappings (Visual modes) |
| `rmapclear` | Clear mappings (Replace mode) |
| `cmapclear` | Clear mappings (Command mode) |
| `mapclear` | Clear mappings (all modes) |
<!-- AUTO-GEN:end RuntimeKeyMap -->

`noremap`, `nnoremap`, `inoremap`, `vnoremap`, `cnoremap` map keys non-recursively
(the right-hand side is replayed verbatim, like Vim's `noremap`).

Command mode mappings apply to every line you type into, as Vim's `cmap` does:
the `:` command line, the `/` and `?` search line, and the LSP rename prompt.

**Key notation:**

| Notation | Meaning |
|:---|:---|
| `a`, `j`, `0` | Regular keys |
| `C-s`, `M-x` | Modifier keys (`C`=Ctrl, `M` or `A`=Alt, `S`=Shift) |
| `Escape`, `Enter`, `Tab` | Special keys |
| `Up`, `Down`, `F1`-`F12` | Arrow and function keys |
| `Space` | Space key |
| `j j`, `g g` | Multi-key sequences (space-separated) |
| `jj`, `gg` | Vim-style concatenated keys (equivalent to `j j`, `g g`) |
| `<leader>` | The keys of the `leader` setting, `\` by default |
| `<C-w>x`, `<Space>w`, `<CR>` | Vim's notation |
| `<Nop>` | No key (`{rhs}` only): `:nnoremap Q <Nop>` |

As in Vim, a mapping keeps the `<leader>` it was defined with. A `{lhs}` with a
`<...>` that names no key, such as `<laeder>w`, is an error. The listings show
the keys of a mapping in Vim's notation, on both sides, however it was written:
`C-s` as `<C-S>`, `Escape` as `<Esc>` and `<leader>` as its keys.
As in Vim, Ctrl with a letter has no case: `C-V` is the same key as `C-v`, and
`C-S-v` is that key too. `[KeyMapping]` reports a `C-V` or `C-S-v` it is given
(not Vim's `<C-V>`), and a `C-S-/`, which is `C-/`. `C-i` is the same key as
`Tab`, and `C-m` as `Enter`: a terminal sends the same for both. When a
`[KeyMapping]` section names one key in two ways, the last valid one is used
(see [Application order](configfile.md#application-order)), and the other is
reported if it maps the key to something else. After a `<...>`, a key
name of moe's own notation, as in `<leader>Enter`, is an error: write it
`<leader><Enter>`. Vim's `<C-[>`, `<C-@>`, `<S-Space>`, `<Nul>`, `<NL>` and
`<Insert>` are not read: write `<Esc>` for `<C-[>`.

A `{rhs}` with a `<...>` key in it is read as Vim reads it, before any command
name: each character is a key, a space and the spaces at the end of the line
too, and `Enter` or `C-w` is its letters. `:nnoremap <leader>w :w<CR>` writes
the file, and `:inoremap ;s some text<Esc>` types `some text`. Without a `<...>`
key, a space separates keys as before: `:inoremap ;s some text` types
`sometext`. `<lt>` is a `<`, and a `<...>` Vim does not read as a key, such as
`<b>`, is its letters. A key Vim reads and moe does not, such as `<Cmd>`,
`<Plug>`, `<SID>`, `<localleader>` or `<Insert>`, is an error. moe's own names,
such as `<Escape>` and `<Ctrl-x>`, are keys here as on the left, though Vim types
their letters. `<Nop>` is no key only as the whole `{rhs}`, and an error with a
space around it. `:map` and `:noremap` map Insert and Replace mode too, unlike in
Vim: to free Space, write `:nnoremap <Space> <Nop>`, as after `:noremap` Space
would type nothing in those modes.

Beside a `<...>` key, a control character typed with Ctrl-V is its key too, as in
Vim: Ctrl-V Enter is `<CR>`. A Ctrl-V there, typed with Ctrl-V Ctrl-V, quotes the
next character: the `<CR>` after it is its letters. Without a `<...>` key, a
control character is not a key, and an Enter at the end is dropped: write `<CR>`
or `<Tab>`. In Insert and Replace mode a `<C-h>` or `<C-j>` in the `{rhs}` does
nothing yet, unlike in Vim: write `<BS>` or `<CR>`.

In `[KeyMapping]`, a bare string that starts with a command name of three or
more letters and has a `<...>` key, such as `"terminal htop <CR>"`, is keys too,
and is reported: write `{ command = "terminal", args = [...] }` to run the
command, or `{ keys = "..." }` for the keys. So is one that starts with
`mode_switch` or `overlay_switch`. The `:map` family says so in its message when
the name is one of moe's own commands, as in `:nmap Q save <CR>`.

The `{rhs}` can take any of these forms:

| RHS form | Meaning |
|:---|:---|
| `<command>` | A registered command name (e.g. `save-and-quit`) |
| `<command> <args...>` | A registered command with arguments |
| `<keys>` | A key sequence replayed as input (e.g. `Escape`, `g g`, `:w<CR>`) |
| `mode_switch <mode>` | Switch to a mode (`normal`, `insert`, `visual`, `replace`, `command`) |
| `overlay_switch <overlay>` | Open an overlay (`command`, `search`, `rename`) |

`mode_switch` and `overlay_switch` are reserved first words. The same RHS forms
work in the `[KeyMapping]` config section.

A right-hand side that starts with a Vim-style `:` command name (`w`, `x`, `q`,
`bd`, `quit`, `bdelete`, ..., the
[aliases](configfile.md#command-mode-command-aliases) except `saveall`) is a key
sequence, as in Vim: `:nnoremap Q w` moves by a word. To run the `:` command,
type it: `:nnoremap C-s :w<CR>`. In the `[KeyMapping]` config section these
names run the `:` command instead. moe's own command names such as `save` and
`undo` stay commands.

**Examples:**

| Command | Meaning |
|:---|:---|
| `:nmap C-s save-and-quit` | Ctrl-S as `:wq` (Normal mode) |
| `:imap jj Escape` | `jj` exits Insert mode |
| `:inoremap jk <Esc>` | `jk` exits Insert mode, in Vim's notation |
| `:nnoremap <leader>w :w<CR>` | `\w` writes the file |
| `:nnoremap Q <Nop>` | `Q` does nothing |
| `:nmap C-a g g` | Ctrl-A goes to first line |
| `:vmap C-c Escape` | Ctrl-C exits Visual mode |
| `:cmap C-a Home` | Ctrl-A moves to line start (Command mode) |
| `:nmap C-e mode_switch insert` | Ctrl-E enters Insert mode |
| `:nmap C-p overlay_switch command` | Ctrl-P opens the command line |
| `:nmap` | List all Normal mode mappings |
| `:map` | List all mode mappings |
| `:nunmap C-s` | Remove Ctrl-S mapping in Normal mode |
| `:nmapclear` | Clear all Normal mode runtime mappings |

</details>

[Go To Top](#table-of-contents)
