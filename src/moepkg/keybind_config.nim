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

## Runtime key-mapping resolution shared by the moerc.toml `[KeyMapping]` loader
## (editor_init.applyKeyMappings) and the runtime `:nmap`/`:noremap` commands.
## It turns an RHS string (plus optional args / force-key-sequence flag) into a
## registered command binding or a key-sequence remap on the registry.

import std/[strutils, tables, options, sequtils]

import key_bindings, modes, command_line, command_line_commands
import key_bindings/commands
from command_handlers/command_passthrough import ViewOpeners
from types/config_types import RhsForm
export RhsForm

proc parseModes(s: string): seq[EditorMode] =
  ## Parse a mode string to a seq of EditorMode enums.
  ## Supports all editor modes plus meta modes:
  ## - "all": all modes except CommandLine
  ## - "visualall": Visual, VisualLine, VisualBlock
  ## Returns empty seq for unknown modes.
  case s.toLowerAscii
  of "normal":
    @[EditorMode.Normal]
  of "insert":
    @[EditorMode.Insert]
  of "visual":
    @[EditorMode.Visual]
  of "visualline":
    @[EditorMode.VisualLine]
  of "visualblock":
    @[EditorMode.VisualBlock]
  of "replace":
    @[EditorMode.Replace]
  of "command":
    @[EditorMode.Command]
  of "filer":
    @[EditorMode.Filer]
  of "quickrun":
    # Backward compatibility: the QuickRun mode was removed, but existing
    # configs may still name it; treat it as Normal mode.
    @[EditorMode.Normal]
  of "buffermanager":
    @[EditorMode.BufferManager]
  of "bookmarkmanager":
    @[EditorMode.BookmarkManager]
  of "backupmanager":
    @[EditorMode.BackupManager]
  of "recoverymanager":
    @[EditorMode.RecoveryManager]
  of "diffviewer":
    @[EditorMode.DiffViewer]
  of "recentfile":
    @[EditorMode.RecentFile]
  of "debug":
    @[EditorMode.Debug]
  of "config":
    @[EditorMode.Config]
  of "references":
    @[EditorMode.References]
  of "documentsymbol":
    @[EditorMode.DocumentSymbol]
  of "callhierarchy":
    @[EditorMode.CallHierarchy]
  of "terminal":
    @[EditorMode.Terminal]
  of "filetree":
    @[EditorMode.FileTree]
  of "all":
    var modes: seq[EditorMode] = @[]
    for m in EditorMode:
      if m != EditorMode.Command:
        modes.add(m)
    modes
  of "visualall":
    @[EditorMode.Visual, EditorMode.VisualLine, EditorMode.VisualBlock]
  else:
    @[]

proc parseOverlay(s: string): Option[OverlayKind] =
  ## Parse overlay string to OverlayKind enum
  case s.toLowerAscii
  of "command":
    some(okCommand)
  of "search":
    some(okSearch)
  of "rename":
    some(okRename)
  else:
    none(OverlayKind)

proc buildModeSwitchCommand*(
    modeStr: string
): tuple[cmd: Option[Command], err: string] =
  ## Build a synthetic `mode_switch` Command from a target-mode string. Shared
  ## by the [KeyMapping] loader and the runtime mapping resolver so the two
  ## cannot drift.
  for opener in ViewOpeners:
    # A listing in Normal mode, not a mode.
    if cmpIgnoreCase(modeStr, opener.view.viewName) == 0:
      return (
        some(
          Command(
            kind: ctAction,
            name: "mode_switch",
            description: "Switch to " & modeStr,
            commandId: opener.commandId,
          )
        ),
        "",
      )
  let targetModes = parseModes(modeStr)
  if targetModes.len == 0:
    return (none(Command), "invalid target mode: " & modeStr)
  (
    some(
      Command(
        kind: ctModeSwitch,
        name: "mode_switch",
        description: "Switch to " & modeStr,
        targetMode: targetModes[0],
      )
    ),
    "",
  )

proc buildOverlaySwitchCommand*(
    overlayStr: string
): tuple[cmd: Option[Command], err: string] =
  ## Build a synthetic `overlay_switch` Command from an overlay string.
  let overlay = parseOverlay(overlayStr)
  if overlay.isNone:
    return (none(Command), "invalid overlay (command|search|rename): " & overlayStr)
  (
    some(
      Command(
        kind: ctOverlaySwitch,
        name: "overlay_switch",
        description: "Switch to " & overlayStr & " overlay",
        targetOverlay: overlay.get,
      )
    ),
    "",
  )

proc attachArgs(
    base: Command, args: seq[string]
): tuple[cmd: Option[Command], err: string] =
  ## Clone `base` with `args` attached. Only command kinds that carry an args
  ## field accept arguments. A name that is also a `:` command takes them as
  ## that command (`save out.txt` is `:w out.txt`), and only those it takes.
  if base.kind notin {ctAction, ctTextObject, ctOperator, ctCustom}:
    return (none(Command), "command '" & base.name & "' does not take arguments")
  var c = cmdlineAliasCommand(base.name).get(base)
  c.args = args
  if c.isExecCmdline:
    let
      line = c.execLine
      action = builtinAction(line.text)
    if action.isSome:
      let err = ParsedCommand(action: action.get, args: line.args).argumentError
      if err.len > 0:
        return (
          none(Command),
          "':" & line.text & "' with [" & line.args.mapIt(it.escape).join(", ") & "]: " &
            err,
        )
  (some(c), "")

const SwitchCommands* = ["mode_switch", "overlay_switch"]
  ## Right-hand sides that take a target, not commands of the registry.

proc resolveRuntimeCommandTarget(
    registry: KeyBindingRegistry, rhsStr: string
): tuple[cmd: Option[Command], err: string] =
  ## Resolve a runtime mapping RHS to a complex Command target. Returns:
  ##   (some cmd, "") -> resolved; caller records it as an rmkCommand mapping
  ##   (none, err)    -> a complex form was attempted but is invalid
  ##   (none, "")     -> not a complex form
  let tokens = rhsStr.splitWhitespace()
  if tokens.len == 0:
    return (none(Command), "")
  case tokens[0]
  of "mode_switch":
    if tokens.len < 2:
      return (none(Command), "mode_switch requires a target mode")
    return buildModeSwitchCommand(tokens[1])
  of "overlay_switch":
    if tokens.len < 2:
      return (none(Command), "overlay_switch requires a target overlay")
    return buildOverlaySwitchCommand(tokens[1])
  else:
    # command-with-args: a registered command name followed by arguments.
    if tokens.len >= 2 and registry.commandRegistry.hasKey(tokens[0]):
      return attachArgs(registry.commandRegistry[tokens[0]], tokens[1 ..^ 1])
    return (none(Command), "")

proc namesExCommand(registry: KeyBindingRegistry, name: string): bool =
  ## True if `name` maps to the `:` command of the same name (`w`, `bd`,
  ## `quit`, ...), where Vim's `:map` would read the name as keys.
  registry.commandRegistry.withValue(name, c):
    return c[].isExecCmdline and c[].execLine.text == name

const RemovedCommands = ["buffer-next-tab", "buffer-prev-tab"]
  ## Commands taken out. A mapping to one is refused as unknown, rather than
  ## typed as the keys of its name. `gt` / `gT` turned the window's own tabs,
  ## which are gone: the tab line lists every buffer, as `:bnext` walks them.

type
  RhsKind = enum
    rkCommand
    rkKeys
    rkError

  RhsTarget = object ## What a right-hand side is.
    case kind: RhsKind
    of rkCommand:
      command: Command
      name: string ## The right-hand side without the blanks around it.
    of rkKeys:
      discard
    of rkError:
      error: string

proc resolveRhs(
    registry: KeyBindingRegistry,
    rhs: string,
    args: seq[string] = @[],
    form = rfAuto,
    exNamesAsKeys = false,
): RhsTarget =
  ## Whether `rhs` is a command or keys. This alone decides it, for the mapping
  ## and its warnings alike. The parameters are those of
  ## `addRuntimeMappingExpanded`.
  if form == rfKeys:
    return RhsTarget(kind: rkKeys)
  # The blanks around a command, such as the line breaks of a multi-line
  # string, are not part of it. Around keys they are kept.
  let
    text = rhs.strip(chars = {' ', '\t', '\r', '\n'})
    tokens = text.splitWhitespace()
  # Vim's `<CR>` makes the whole of `save <CR>` keys, before any command name.
  if form == rfAuto and args.len == 0 and rhsIsVimNotation(text):
    return RhsTarget(kind: rkKeys)

  if tokens.len > 0:
    if tokens[0] in RemovedCommands:
      return RhsTarget(kind: rkError, error: "unknown command '" & tokens[0] & "'")
    if exNamesAsKeys and registry.namesExCommand(tokens[0]):
      return RhsTarget(kind: rkKeys)
    let (cmd, err) =
      if registry.commandRegistry.hasKey(text):
        if args.len > 0:
          attachArgs(registry.commandRegistry[text], args)
        else:
          (some(registry.commandRegistry[text]), "")
      elif args.len == 0:
        resolveRuntimeCommandTarget(registry, text)
      else:
        (none(Command), "")
    if err.len > 0:
      return RhsTarget(kind: rkError, error: err)
    if cmd.isSome:
      return RhsTarget(kind: rkCommand, command: cmd.get, name: text)

  if form == rfCommand or args.len > 0:
    var error = "unknown command '" & text & "'"
    if args.len == 0 and parseRhsKeys(rhs, registry.leader).error.len == 0:
      error.add " (write { keys = ... } for keys)"
    return RhsTarget(kind: rkError, error: error)
  RhsTarget(kind: rkKeys)

proc addRuntimeMappingExpanded*(
    registry: KeyBindingRegistry,
    mode: EditorMode,
    lhsStr: string,
    rhsStr: string,
    noremap = true,
    args: seq[string] = @[],
    form = rfAuto,
    exNamesAsKeys = false,
    view = mskNone,
): string =
  ## Runtime `:nmap` / `[KeyMapping]` entry point. Understands complex RHS forms
  ## (`mode_switch <mode>`, `overlay_switch <overlay>`, `<command> <args...>`) in
  ## addition to the bare command name / key sequence handled by
  ## addRuntimeMapping. An RHS with Vim's `<...>` keys (`:w<CR>`) is read as
  ## keys, as Vim reads it. `form` is how the config wrote it: `rfKeys` skips
  ## command resolution, `rfCommand` takes only a command. Explicit `args`
  ## attaches arguments to a registered command without whitespace-splitting (so
  ## args may contain spaces). `exNamesAsKeys` (the `:map` commands) reads an RHS
  ## that starts with a `:` command name as keys, as Vim does: `:nnoremap Q w`
  ## moves by a word. `view` is as in `addRuntimeMapping`. Returns "" on success,
  ## an error message otherwise.
  let target = registry.resolveRhs(rhsStr, args, form, exNamesAsKeys)
  case target.kind
  of rkCommand:
    registry.setRuntimeCommandMapping(
      mode, lhsStr, target.name, target.command, noremap, view
    )
  of rkKeys:
    registry.addRuntimeMapping(mode, lhsStr, rhsStr, noremap, asKeys = true, view)
  of rkError:
    target.error

proc commandReadAsKeys(
    registry: KeyBindingRegistry, rhs: string, exNamesAsKeys: bool
): string =
  ## The command name a bare RHS starts with though a `<...>` key makes it all
  ## keys (`save <CR>`), or "". A name of 1 or 2 letters is more likely keys
  ## (`dd<Esc>`).
  if not rhsIsVimNotation(rhs) or
      registry.resolveRhs(rhs, exNamesAsKeys = exNamesAsKeys).kind != rkKeys:
    return ""
  let name = rhs.strip.split({'\0' .. ' ', '<'}, maxsplit = 1)[0]
  if name in SwitchCommands or (name.len >= 3 and registry.commandRegistry.hasKey(name)):
    name
  else:
    ""

const ReadAsKeysNote = "treated as a key sequence for its <...> key"

proc configReadAsKeysNote*(registry: KeyBindingRegistry, rhsStr: string): string =
  ## What to write in [KeyMapping] for the command a bare RHS names but is read
  ## as keys, or "".
  let name = registry.commandReadAsKeys(rhsStr, exNamesAsKeys = false)
  if name.len == 0:
    return ""
  let asCommand =
    if name in SwitchCommands:
      "\"" & name & " <target>\" with no <...> key to switch"
    else:
      let
        args = rhsStr.splitWhitespace()[1 ..^ 1]
        takesArgs =
          args.len > 0 and attachArgs(registry.commandRegistry[name], args).err.len == 0
      "{ command = \"" & name & "\"" & (if takesArgs: ", args = [...]" else: "") &
        " } to run the command"
  asCommand & ", or { keys = ... } (" & ReadAsKeysNote & ")"

proc mapReadAsKeysNote*(registry: KeyBindingRegistry, rhsStr: string): string =
  ## The note of a `:map` command whose RHS names a command but is read as keys,
  ## or "". The name of a `:` command is always keys there.
  let name = registry.commandReadAsKeys(rhsStr, exNamesAsKeys = true)
  if name.len > 0 and not registry.namesExCommand(name):
    result = "not the command " & name & ": " & ReadAsKeysNote

proc looksLikeUnknownCommand*(registry: KeyBindingRegistry, rhsStr: string): bool =
  ## Heuristic for catching a command-name typo in a bare [KeyMapping] RHS. An
  ## identifier-like token (3+ word chars) that is not a registered command and
  ## tokenizes into one single-char combo per character (a Vim-concat key
  ## sequence) almost always means a typo'd command rather than an intentional
  ## key sequence. The RHS is still applied as a key sequence; the caller only
  ## surfaces a warning. Special keys like "Escape" parse to a single combo, so
  ## the length check below excludes them.
  if registry.resolveRhs(rhsStr).kind != rkKeys:
    return false
  let rhsStr = rhsStr.strip
  if rhsStr.len < 3:
    return false
  if not rhsStr.allCharsInSet({'a' .. 'z', 'A' .. 'Z', '0' .. '9', '_'}):
    return false
  parseKeyString(rhsStr).len == rhsStr.len
