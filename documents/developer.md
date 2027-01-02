# Developer documentation

This document describes how to build, test, debug, and contribute to moe.

## Source layout

```
src/
  moe.nim              # Entry point (main loop, command-line arg handling)
  moepkg/              # Editor implementation
    logger.nim         # File-based debug logger
    message_log.nim    # In-memory message / LSP message log
    cmdline.nim        # Command-line argument parsing
    command_handlers/  # Command-mode dispatchers
    config/            # Config file loading
    ...
tests/                 # std/unittest test suites (test_<module>.nim)
tools/                 # Build/test helpers, doc generators
documents/             # User and developer documentation
example/               # Sample configs and themes
```

## Building

Building from source requires [Nim](https://nim-lang.org) 2.2.4 or higher and [git](https://git-scm.com).

### Installing from source

```sh
git clone https://github.com/fox0430/moe
cd moe
nimble install -y
```

To update the installed moe, pull and install again from the moe checkout.
`-y` answers the prompt to overwrite the installed version, which stays the same between commits.

```sh
git pull
nimble install -y
```

If you use `nimble setup` (for example to run the tests), also run it after `git pull`
and before `nimble install -y` to update `nimble.paths`:

```sh
nimble setup
```

### Build commands

```sh
nimble build           # Default build
nimble release         # Optimized release build (-d:release)
nimble debug           # Debug build (--debugger:native, -d:debug)
```

The resulting binary is `./moe`.

### Updating dependencies with `nimble.paths`

`nimble setup` generates `nimble.paths` (not tracked by git), which points the compiler at the library versions pinned in `nimble.lock`, and a `config.nims` that includes it.
`nimble build` and direct `nim c` then use those paths, and neither `nimble build` nor `nimble install -d` updates them.
Because `config.nims` also turns off the default package path, deleting only `nimble.paths` makes direct `nim c` fail to find the libraries.
`nimble.paths` does not select the compiler: `nimble build` uses the `nim` pinned in `nimble.lock` unless `--useSystemNim` is given, while direct `nim c` uses the one on `PATH`.

Run `nimble setup` again whenever `nimble.lock` changes, for example after pulling:

```sh
git pull
nimble setup           # Install the pinned dependencies and update nimble.paths
nimble build
```

A plain `nimble setup` and `nimble lock` leave the optional Matter dependency out of
`nimble.paths`. The `setup` command in [Optional Matter syntax backend](#optional-matter-syntax-backend)
adds it, but it fails on Nimble 0.26.0 and 0.26.2. It works on 0.24.1, where it may
select versions newer than `nimble.lock`.

To move the dependencies themselves to newer versions, update the lock file first
(`--refresh` requires Nimble 0.26.0 or newer):

```sh
nimble lock --refresh          # All libraries (keeps the pinned nim)
nimble lock --refresh celina   # Or only the named ones
nimble setup                   # Update nimble.paths to match
```

Commit the `nimble.lock` change after checking that the tests pass. If moe needs
the newer version, raise the matching `requires` in `moe.nimble` as well.

## Running tests

Use the parallel test runner; `nimble test` is **not** the recommended path because it runs serially.
The runner compiles each test with plain `nim c`, so run `nimble setup` first to generate `nimble.paths`
(see [Updating dependencies with `nimble.paths`](#updating-dependencies-with-nimblepaths)).

```sh
nimble ptest                  # Run all tests in parallel (one job per logical CPU)
MOE_TEST_JOBS=8 nimble ptest  # Override job count
```

Some tests are skipped when optional tools are not available:

- Clipboard tests: xclip or xsel with `DISPLAY` set, or wl-clipboard with `WAYLAND_DISPLAY` set
- LSP end-to-end tests: [lasm](https://github.com/fox0430/lasm)
- Some QuickRun tests: gcc
- Some background process tests: python3

Environment variables understood by the runner (`tools/paralleltest.nim`):

| Variable             | Purpose                                            |
|----------------------|----------------------------------------------------|
| `MOE_TEST_JOBS`      | Parallel job count (default: logical CPU count)    |
| `MOE_TEST_TIMEOUT`   | Per-file timeout in seconds (default: 120, 0 off)  |

The runner records how long each file took in `moe-test/ptest_durations.tsv` under
the user's cache directory, and the next run starts the longest files first so that
no long one starts last. Files with no recorded time start before the others; delete
the file to forget the times.

Installing [ccache](https://ccache.dev/) is optional, but it makes `nimble ptest` much
faster after switching between branches or worktrees. Put its compiler wrappers first in
`PATH` (`/usr/lib/ccache/bin` on Arch Linux, `/usr/lib/ccache` on Debian and Ubuntu):

```sh
PATH="/usr/lib/ccache/bin:$PATH" nimble ptest
```

A few tests (`SequentialTests` in `tools/test_sharding.nim`) are compiled with the
others but run after them. The clipboard ones run one at a time with the display;
the rest run side by side without it, except `TerminalTests`, which run alone because
they take over the terminal.

### Test groups

Most of a small test's time goes to compiling the editor it imports. A
`tests/test_group_<topic>.nim` imports several such tests so that they are compiled once,
as one program; the runner runs the group and skips its members. A new test needs no
group, and a member still runs by itself:

```sh
nim c -r tests/test_join.nim
```

Members share one process, so keep a test out of the groups when it changes global state
without restoring it (the working directory, environment variables, theme colors), or
when it needs a module such as `handler.nim`, which installs hooks when imported, to be
absent.

Test files live under `tests/` and follow the `test_<module>.nim` naming convention. They use `std/unittest` (`suite` / `test` / `check`) and are compiled with the chronos async backend (`tests/config.nims` sets `-d:asyncBackend=chronos`).

For async tests, define an inner `proc runTest(): Future[T] {.async.}` and drive it with `waitFor`.

## Embedded host results

Embedded frontends can set `Editor.hostResultFilter` to take ownership of selected
`HandlerResult` values. Returning `true` queues the result and skips Moe's native
side effects and mode transitions. Consume requests in order with
`takeHostResultRequest()` on the editor thread, then apply the frontend's tab,
pane, or viewer operation before processing further input.

Unlike `hostCommandFilter`, this hook also covers window keys, runtime mappings,
`mode_switch` viewer entries, and Filer split-open actions. Declining a result
preserves Moe's normal behavior. The command hook remains available for custom
commands or interception before command validation. It sees an abbreviated name
such as `:ve` with `action == claUnknown` and the real action in
`abbreviatedAction`, so that a host can define the name itself.

The `moepkg/frontend` facade exports `HostResultFilter`, `HandlerResult`,
`HandlerResultKind`, `TerminalSwitch`, `PickerSourceKind`, and `takeHostResultRequest`. A host-owned quit result leaves
the command overlay and keeps the engine running so the frontend can manage its
own lifecycle.

Queuing a host-owned result stops the current macro or mapping replay, including
typed Ex commands and `@:` repeats. Remaining replay keys are discarded so they
cannot act on the original buffer before the frontend applies the request.
Host-owned errors still abort replay; the host only owns their presentation.
`hostResultRequestCount()` reports the total requests queued, even after they
are consumed, so dispatch can detect a new request when the filter drains
earlier requests during the same call.

A host that owns `hrTheme` also receives `:theme` without a name, which asks to
show the current theme: `hrThemeName` is then empty.

A host that owns `hrEnterTerminal` to open terminals of its own should own
`hrSwitchTerminal` too, whose `terminalSwitch` says what `:tgterm`, `:termnext`
or `:termprevious` asks for. Moe knows only its own terminals: with none,
a declined `:tgterm` asks for a new one through `hrEnterTerminal` every time.
`:terms` arrives as `hrPickerEnter` with `some(psTerms)` as `pickerSpec.source`,
so such a host should take that too, and decline the other sources to leave them
to Moe's picker.

For Git status in embedding frontends, see
[Git updates in embedding frontends](embedding-git.md).

## Code formatting

The repository is formatted with [`nph`](https://github.com/arnetheduck/nph). CI fails if `src/` or `tests/` is not formatted:

```sh
nph src/ tests/
```

## Debug logging

moe ships with a thread-safe file logger (`src/moepkg/logger.nim`) that writes to a log file *outside* the TUI so it does not corrupt the screen.

### Enabling the logger

Logging is **off by default**. Enable it with a command-line flag:

```sh
moe -d                 # or --debug
moe --debug --clear-log    # Also truncate the existing log file on start
```

To truncate the log on every start with `--debug`, set this in the config file (it does not enable logging by itself):

```toml
[Log]
clearOnStart = true    # Truncate log file when starting in debug mode
```

### Log file location

- Primary: `./moe-debug.log` (current working directory)
- Fallback: `/tmp/moe-debug.log` (used if the primary path is not writable)

### Writing log entries

`logger.nim` exposes a global logger and four convenience procs. Import it directly — do *not* use `std/logging`.

```nim
import moepkg/logger

logDebug("mymodule", "entering foo()")
logInfo("mymodule",  "loaded config from " & path)
logWarn("mymodule",  "fallback theme in use")
logError("mymodule", "request failed: " & err.msg)
```

Each entry is written as:

```
[2026-05-24 12:34:56] [DEBUG] [mymodule] entering foo()
```

The convenience procs are `gcsafe` and have `raises: []`, so they are safe to call from async handlers and `proc` bodies that disallow exceptions.

## In-editor log viewers

Some information is kept only in memory (it is not flushed to disk) and is viewed through editor commands.

### `:log` / `:messages` — editor message log

Stores command-line messages (errors, save notifications, etc.) emitted by `addMessageLog` (`src/moepkg/message_log.nim`). Use this to recover a message that disappeared from the command line too quickly to read.

```nim
import moepkg/message_log

addMessageLog("saved: " & path)
```

### `:lsplog` — LSP message log

Same mechanism as `:log` but scoped to LSP traffic. Populate it with `addLspMessageLog`.

### `:debug` — debug viewer

Opens a vertical split with a live (~500 ms refresh) dump of internal editor state: active window node, buffer status, search state, macro state, visual selection, jump list, and LSP state.

While the viewer has the focus, `statusMessage` and `lastText` show `-`; go to another window to see them. The refreshes wait while a command waits for its keys, a search is typed, the mouse drags, a smooth scroll runs or a yank is lit.

Which sections are shown is controlled by the `[Debug.*]` tables in `moerc.toml`. See `example/moerc.toml` for the full list of toggles (`Debug.WindowNode`, `Debug.EditorView`, `Debug.BufferStatus`, `Debug.Search`, `Debug.MacroState`, `Debug.Visual`, `Debug.JumpList`, `Debug.Lsp`).

## Adding a syntax language

Syntax highlighting is dispatched from `getNextToken` in `src/moepkg/syntax/dispatch.nim`. It is the only module that imports every `syntax_*` lexer, and no lexer imports it. Markdown code fences go through the same dispatch: `codeBlockDelegate` in `syntax_markdown.nim` names the language of the next token, and `dispatch.nim` calls its lexer on the block's body alone, which ends before the closing fence line. A lexer therefore needs no knowledge of Markdown fences. To add a language:

1. Add a `lang<Name>` value to the `SourceLanguage` enum.
2. Add an entry in `sourceLanguageToStr`, and any lowercase abbreviations in `sourceLanguageAliases`, so filetype detection and LSP language IDs round-trip.
3. Add a `case` arm in `languageNextToken` (`dispatch.nim`) that dispatches to `<name>NextToken`. The `case` is exhaustive, so a missing arm is a compile error.
4. Implement the tokenizer in `src/moepkg/syntax/syntax_<name>.nim`.
5. If the tokenizer carries multi-line state (block comments, raw/long strings, template literals, mode flags, …), put it in a `<Name>State` object under `LangState` in `tokenizer.nim`, seed the initial value in `defaultLangState`, and access it as `g.lang.<name>.<field>`. Do **not** add fields directly to `GeneralTokenizer`; those are silently dropped by the incremental highlighter's capture/restore.
6. **Any language whose tokenizer touches a `LangState` member (or otherwise carries state across lines via `g.state`) requires an entry in `tests/test_highlight_fuzz.nim`**: a `<name>Corpus` proc with snippets that exercise every stateful path, a `runFuzz` test in the `Incremental Highlight Fuzz` suite, and an entry in the `Monotonic-advance guard` corpora table. The fuzz suite is the only automated check that the incremental output matches a full reparse under random edits.
7. Register the file extension(s) in `detectLanguage` (`src/moepkg/highlight.nim`) so buffers pick up the new language automatically.
8. Run `nimble gendocs` to update the filetype list in `documents/configfile.md`.

## Documentation generators

Parts of `documents/` are auto-generated from source. Regenerate them after changing config options, commands or languages:

```sh
nimble gendocs         # Both config and howtouse
nimble genhowtouse     # Just documents/howtouse.md
```

## Optional Matter syntax backend

Enable the `matter` Nimble feature to install and build the TextMate-grammar
engine (Nimble 0.24.1 or newer):

```sh
nimble --parser:declarative --features:matter build -d:release
```

For direct compiler invocations, install the optional dependencies first, then
build with `-d:moe.matter` or `-d:features.moe.matter`:

```sh
nimble --parser:declarative --features:matter install -d -y
nimble --parser:declarative --features:matter setup
nim c -d:release -d:moe.matter --out:moe src/moe.nim
```

Moe does not embed or implicitly select any TextMate grammars. A Matter-enabled
build continues to use the builtin tokenizer until a grammar is explicitly
provided. Host applications can opt a buffer or an editor into Matter by passing
grammar text through the public API:

```nim
let grammar = readFile("Nim.tmLanguage.json")
editor.setMatterGrammar(langNim, grammar, "Nim.tmLanguage.json")
# Or limit the opt-in to one buffer:
buffer.setMatterGrammar(langNim, grammar, "Nim.tmLanguage.json")
```

For standalone Moe, place JSON `.tmLanguage.json` or XML plist `.tmLanguage`
files inside Moe's configuration directory (normally `~/.config/moe`) and name
them in `moerc.toml`. Relative subdirectories are allowed; absolute paths and
paths escaping the configuration directory are rejected:

```toml
[Highlight]
backend = "matter"
matterGrammarFiles = ["grammars/Nim.tmLanguage.json"]
```

Config-loaded roots are matched to Moe languages by their declared TextMate
`scopeName`; additional listed grammars may satisfy external includes. The API
overload associates the supplied root with its `SourceLanguage` explicitly, so
custom scope names are supported there.

TextMate scopes select the existing Moe theme slots. Common mappings include:

| Scope family or role | Moe theme slot |
| --- | --- |
| HTML/XML/JSX/Astro/NIF tags and CSS element selectors | `builtin` |
| Markup attributes, CSS class/id selectors, object properties and fields | `property` |
| JSON/HCL keys, YAML key tags, TOML/CSS property names | `property` |
| Class/type names, inherited classes, namespaces, modules and packages | `typeName` |
| Functions and shell command names | `functionName` |
| Named constants, enum members, built-in variables, `self`/`this`, null/undefined | `builtin` |
| Numeric literals, CSS hex colors, dates/timestamps, NaN/infinity | `decNumber` |
| Strings, character escapes/entities and Go runes | `stringLit` |
| C/C++ macro names | `preprocessor` |
| Markdown headings and section names | `builtin` |

The Markdown color keys (`markdownHeading` and the others) are used only by
the builtin backend. The Matter backend does not map any scope to them.

The most specific recognized scope wins, including expressions embedded in
strings and quoted mapping keys. Comment scopes take priority so reserved-word
highlighting stays available inside documentation comments. Unknown scopes and
unclassified punctuation retain the default foreground. These mappings reuse
the current palette and apply to caller-supplied grammars as well as grammars
from Matter's catalog.

C/C++ pragma argument and section-label captures retain the surrounding
`preprocessor` color. Regexp character classes, named groups/backreferences,
and format placeholders retain their surrounding `stringLit` color instead of
being treated as markup tags or named constants.

Embedders can add scope-category overrides to a grammar set:

```nim
import moepkg/syntax/[matter_backend, tokenizer]
import moepkg/types/highlight_types

let rules = [
  MatterScopeRule(
    scope: "constant.other.placeholder",
    within: "string",
    action: MatterScopeAction.inheritParent,
  ),
  MatterScopeRule(
    scope: "entity.name.custom",
    category: mccType, # useCategory is the default action
  ),
]
let grammars = newMatterGrammarSet(
  [MatterGrammarSource(content: grammar, language: langNim)],
  scopeRules = rules,
)
buffer.setMatterGrammarSet(grammars)
buffer.setHighlightBackend(hbMatter)
```

`scope` matches the current scope or its dotted descendants; it is not a
wildcard pattern. `within` is optional and uses Matter's scope-selector syntax,
including ordered ancestor paths, alternatives and exclusions. It is matched
against ancestors only, excluding the current scope and its descendants.
Selectors are parsed once when the grammar set is created.

Use commas for top-level alternatives (`"string, meta.preprocessor"`), or put
pipe alternatives inside parentheses (`"(string | meta.preprocessor)"`). Matter's
parser is permissive: unknown characters are ignored, an empty alternative such
as `", string"` matches unconditionally, and a top-level pipe in
`"string | meta.preprocessor"` discards the pipe and everything after it. Avoid
empty alternatives and unsupported characters; Moe does not fully validate
selector syntax. A non-empty `within` that produces no selectors, such as
whitespace alone or `"*"`, raises `TextMateGrammarError`. Use `within: ""` (or
omit the field) for an unrestricted rule.

Resolution still proceeds from inner to outer. At each scope, the last matching
override wins before the default mapping. `useCategory` assigns a category;
`inheritParent` skips that scope and continues outward, returning the default
category if no ancestor supplies one. An override on an outer string therefore
does not suppress a recognized identifier or property inside an expression.
Comment scopes retain priority so Moe's reserved-word highlighting stays active.
With no rules, existing mappings are unchanged.

Use `grammars.withMatterScopeRules(rules)` to derive a set with replacement
rules, or pass `[]` to remove overrides. The original set and existing line
states retain their rules. Grammar replacement through `withMatterGrammar`
preserves overrides. Install the derived set on a buffer to invalidate its
highlight cache; rule changes participate in grammar-set configuration equality.
The API performs no filesystem access and an empty `scope` prefix raises
`TextMateGrammarError`. Overrides select existing theme categories; this API
does not supply custom RGB colors or change the theme palette.

The existing `[Standard] syntax` toggle enables/disables rendering for either
backend. Reloading config switches existing buffers and invalidates their syntax
caches. A binary compiled without either Matter define uses builtin highlighting
even if the config requests Matter. A Matter-enabled binary also falls back per
language when no valid grammar was supplied. Diff and Log always retain Moe's
builtin lexer.

Matter shares Moe's progressive-load and budgeted incremental paths, per-line
length cap, reserved-word colours, and URI/LSP/diagnostic overlays. Tokenization
has a soft 20ms per-line limit: a timeout or grammar error makes that line and
following lines plain until a reparse starts from an earlier successful state
or the backend is reset. This avoids caching a partial multiline state. Debug
builds and expensive grammars (notably C++) may reach this limit more often.
Debug logging records these failures; see the logging section above.
Build with `-d:matterTimeLimitMs=N` to adjust the soft deadline (`0` disables it).

Moe never downloads grammars. The config path reads only the files explicitly
listed by the user; the API path performs no filesystem access. Grammar licenses
and provenance remain the responsibility of the user or embedding application.

Run the optional tests with
`nim c -r -d:features.moe.matter tests/test_matter_backend.nim` and
`nim c -r -d:features.moe.matter -d:matterTimeLimitMs=0 tests/test_highlight_matter.nim`.

## Contributing

Bug reports, feature requests, and pull requests are welcome. Before opening a PR:

1. Run `nimble ptest` locally and make sure it passes.
2. Run `nph ./` so the formatting check passes in CI.
3. If you changed config keys or commands, run `nimble gendocs` and commit the generated `documents/*.md` updates.
