[![](https://github.com/fox0430/moe/workflows/Build/badge.svg)](https://github.com/fox0430/moe/workflows/Build)
[![](https://github.com/fox0430/moe/workflows/CFF/badge.svg)](https://github.com/fox0430/moe/workflows/CFF)
[![](https://github.com/fox0430/moe/workflows/Tests/badge.svg)](https://github.com/fox0430/moe/workflows/Tests)
[![](https://img.shields.io/badge/License-GPLv3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)

## moe

A command line based editor inspired by Vim written in Nim.

This project's goals are easily customizable, high productivity, user friendly, and high performance editor.

![moe](https://github.com/user-attachments/assets/91fa8fb6-f013-4196-9a76-0919d99452f5)

## Features

- Written in [Nim](https://nim-lang.org)

- [Selectable buffer backend](https://github.com/fox0430/moe/blob/develop/documents/features.md#buffer-backends) ( >= 0.5.0 )
  - GapBuffer
  - Sqrt Decomposition
  - Rope (B-tree)
  - Piece Table (RB-Tree)

- UTF-8 and other encodings support (Incomplete)

- Vim like mode (Normal, Insert, Visual, Replace, Command, Filer, etc...)

- Vim like keybinds

- Undo/redo

- Syntax highlighting:
  - C, C++
  - C#
  - CSS/SCSS
  - Go
  - Haskell
  - HTML
  - Java
  - JavaScript/JSX
  - JSON/JSONC
  - LaTeX
  - Lisp:
    - Common Lisp
  - Lua
  - Markdown/R Markdown
  - Nim
  - Python
  - Rust
  - Shell languages:
    - Bash
    - Fish
    - Zsh
  - Tcl
  - TOML
  - TypeScript/TSX
  - Vimscript
  - XML
  - YAML
  - Others: Astro, Dockerfile, Hyprland (Hyprlang), Log files

- Auto-completion

- Configuration file (TOML)

- Configuration mode (UI)

- Tab line

- Indentation lines

- Highlight current words

- Highlight/Delete trailing spaces

- Auto close/delete paren

- Simple auto indent

- Incremental search

- Fuzzy search (WIP)

- Auto save

- Suggestions in Command mode

- TrueColor (24bit color)

- VSCode themes

- Build on save

- QuickRun

- Automatic backups

- Vim like register

- Git support

- Bookmarks

- Syntax checker

  - Nim

- [EditorConfig](https://editorconfig.org) support

- Macros

- Terminal ( >= 0.5.0 )

- Language Server Protocol (WIP)

  - Completion

  - Diagnostics

  - Signature Help

  - Inlay Hints

  - Hover

  - Goto definition

  - Find References

  - Call Hierarchy

  - Document Highlight

  - Document Link

  - Code Lens

  - Document Formatting

  - Rename

  - Semantic Tokens

  - Folding Range

  - Selection Range

  - Document Symbol

## Planned features

- Snippets

- Spell checker

- Edit files over ssh

- Plugin system

- Supports huge file

## Install

We recommend Linux environments.

### Requires


- [Nim](https://nim-lang.org) 2.2.4 or higher

- [git](https://git-scm.com)


- [xclip](https://github.com/astrand/xclip) v0.13 or higher (Option on GNU/Linux)

- [xsel](http://www.kfish.org/software/xsel/) (Option on GNU/Linux)

- [wl-clipboard](https://github.com/bugaevc/wl-clipboard) (Option on GNU/Linux)

Version <= 0.4.0 (Ncurses base)

- [Ncurses](https://invisible-island.net/ncurses) 6.1 or higher

```sh
nimble install moe
```

Check [detail](https://github.com/fox0430/moe/blob/v0.4.0/documents/overview.md)

Version >= 0.5.0 ([Celina](https://github.com/fox0430/celina) base)

```sh
nimble refresh               # Update the nimble package list
nimble install -y moe@#head  # Install moe from the head of the GitHub repository
```

Check [detail](https://github.com/fox0430/moe/blob/develop/documents/overview.md)

## Usage

[Documents (Celina base)](https://github.com/fox0430/moe/blob/develop/documents/index.md)

[Documents (Ncurses base)](https://github.com/fox0430/moe/tree/v0.4.0/documents)

The index.md and configfile.md in the Ncurses base documents link to the
develop branch, which describes the Celina base. Open the files from the list
above instead, and use the
[v0.4.0 example configuration](https://github.com/fox0430/moe/blob/v0.4.0/example/moerc.toml).

### Embedding Moe

Build non-terminal frontends with `-d:moe.embedded` and import
`moepkg/frontend`. Embedded mode keeps Moe's editor engine and frontend-neutral
input API available on Windows, while disabling Moe-owned clipboard integration
by default. It also excludes Moe's terminal state, handler, renderer, and POSIX
PTY backend from the build, and imports only Celina's platform-neutral value
types instead of its POSIX terminal runtime. The embedding frontend owns the
native clipboard and terminal UI; terminal commands report that the mode is
unavailable.

See [Git updates in embedding frontends](https://github.com/fox0430/moe/blob/develop/documents/embedding-git.md)
for how Moe and the host share Git status work.

## The origin of the name
moe is a recursive acronym for "moe is an optimal editor".

And one more, it comes from the Japanese slang 萌え(moe).

## Contributing, bug reports, feature request
Welcome❤

## Community

Ask me anything!

 - [Discord](https://discord.gg/UaJPnCF)

## License

GNU General Public License version 3
