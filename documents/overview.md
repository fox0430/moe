# Overview

moe is a terminal text editor with Vi/Vim-style modes and key bindings,
so you can start using it right away if you know Vi or Vim.
See [How to use](howtouse.md) for the available modes and commands.

## Requirements

- [Nim](https://nim-lang.org) 2.2.4 or higher
- [git](https://git-scm.com)

## Install / Update

Install with nimble. Run the same commands again to update it:

```sh
nimble refresh               # Update the nimble package list
nimble install -y moe        # Install the latest release
```

To install the latest development version instead, use
`nimble install -y moe@#head`.

To build from source or run the tests, see [developer.md](developer.md).
