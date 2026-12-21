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

## TOML configuration loader entry point.
##
## This module is the orchestrator. Most sections are loaded and serialized by
## the whole-config dispatch macros (`generateSectionLoaders` /
## `generateSectionSerializers` from `config_macros`), which derive the section
## set from `EditorConfig`'s `{.cfgSection.}` fields so it cannot drift from the
## type. Sections without a `{.cfgSection.}` (Theme, Lsp, Debug, KeyMapping,
## QuickRun, Hook, CommandAliases, ShellCommands, DisabledCommandAliases,
## Filetype) and the nested `[StartUp.*]` tables are dispatched by hand here,
## using the helpers from `config_loader/<section>.nim`. `[Lsp]` is dispatched by hand because its
## parent table also holds the dynamic `[Lsp.<languageId>]` keyspace, but its
## body is derived from `LspConfig` all the same (see `config_loader/lsp`).
## `[QuickRun]` and `[Hook]` are by hand because the dispatch macros do not
## model their `[[QuickRun.entries]]` / `[[Hook.entries]]` arrays of tables.
## Those sub-modules are re-exported so external callers (`editor.nim`,
## `command_handlers/*`, etc.) can keep `import config_loader` unchanged.

import std/[options, os, strutils, tables]

import pkg/[parsetoml, results]

import config, config_dir, config_sources, color, config_macros, path_key
from key_bindings import DefaultLeader, parseLeader

when defined(moe.matter) or defined(features.moe.matter):
  import syntax/matter_backend
  import syntax/tokenizer

import
  config_loader/[
    base,
    merge,
    save_base,
    simple,
    debug,
    lsp,
    theme as themeLoader,
    keymapping,
    user_commands,
    hooks as hooksLoader,
    quick_run as quickRunLoader,
    filetype as filetypeLoader,
    picker as pickerLoader,
    write_or_restore,
  ]
export
  base, save_base, simple, debug, lsp, themeLoader, keymapping, user_commands,
  hooksLoader, quickRunLoader, filetypeLoader, pickerLoader

# Every top-level section name moerc.toml accepts. Each sub-module owns the
# names it handles; "StartUp" is the parent table of `[StartUp.FileOpen]` and
# `[StartUp.FileTree]` so it belongs to the orchestrator.
const KnownTopLevelSections* =
  @SimpleSectionNames &
  @[
    DebugSectionName, LspSectionName, ThemeSectionName, KeyMappingSectionName,
    QuickRunSectionName, HookSectionName, FiletypeSectionName, "StartUp",
  ] & @UserCommandsSectionNames

# The sub-tables of [StartUp].
const StartUpSubSectionNames* = ["FileOpen", "FileTree"]

when defined(moe.matter) or defined(features.moe.matter):
  proc loadMatterGrammarFiles(
      configPath: string,
      config: var HighlightConfig,
      vr, configVr: var ValidationResult,
      reader: var SourceReader,
  ) =
    ## Load only files contained by the directory holding moerc.toml. Grammar
    ## contents stay in memory; Matter itself never performs implicit I/O.
    ## The issues with a file go in `vr`, those with an entry, which no file is
    ## read for, in `configVr`: they are moerc.toml's.
    let configDir = normalizedPath(absoluteName(parentDir(configPath)))
    var sources: seq[MatterGrammarSource]
    for fileName in config.matterGrammarFiles:
      let grammarPath = normalizedPath(absoluteName(configDir / fileName))
      if fileName.isAbsolute or not grammarPath.isRelativeTo(configDir):
        configVr.addError(
          "Highlight.matterGrammarFiles", fileName, "relative path inside " & configDir
        )
      else:
        let (state, content) = reader.read(grammarPath, cfrGrammar)
        let kept = reader.prior.grammars.getOrDefault(grammarPath)
        var problem = ""
        if state == fsMissing:
          vr.addError(
            "Highlight.matterGrammarFiles", fileName, "readable TextMate grammar file"
          )
          continue
        elif content.isNone:
          problem = "readable TextMate grammar file"
        else:
          let source = MatterGrammarSource(
            content: content.get, path: grammarPath, language: langNone
          )
          try:
            # Validate each source separately so one malformed file does not
            # prevent other configured grammars from remaining available.
            discard newMatterGrammarSet([source])
            reader.next.grammars[grammarPath] = source.content
            sources.add(source)
            continue
          except CatchableError as error:
            problem = "valid TextMate grammar: " & error.msg
        vr.addError("Highlight.matterGrammarFiles", fileName, problem)
        # Being edited: the one in use stays.
        if grammarPath in reader.prior.grammars:
          reader.next.grammars[grammarPath] = kept
          sources.add(
            MatterGrammarSource(content: kept, path: grammarPath, language: langNone)
          )
    config.matterGrammarSet = newMatterGrammarSet(sources)

proc takeStatusLineMerge(toml: TomlValueRef, vr: var ValidationResult): bool =
  ## Drop the removed `[StatusLine] merge` key and return whether it was true.
  ## `false` was the default `:putConfigFile` wrote, so it passes silently.
  if not toml.getTable().hasKey("StatusLine") or
      toml["StatusLine"].kind != TomlValueKind.Table:
    return false
  let table = toml["StatusLine"].getTable()
  loadBool(table, "merge", result, vr, "StatusLine")
  table.del("merge")
  if result:
    vr.addDeprecated("StatusLine.merge", "use multipleStatusLine = false instead")

proc dropBufferCycleAcrossWindows(toml: TomlValueRef, vr: var ValidationResult) =
  ## Drop the removed `[Standard] bufferCycleAcrossWindows` key. `true` was the
  ## default `:putConfigFile` wrote, so it passes silently.
  if not toml.getTable().hasKey("Standard") or
      toml["Standard"].kind != TomlValueKind.Table:
    return
  let table = toml["Standard"].getTable()
  if not table.hasKey("bufferCycleAcrossWindows"):
    return
  var across = true
  loadBool(table, "bufferCycleAcrossWindows", across, vr, "Standard")
  table.del("bufferCycleAcrossWindows")
  if not across:
    vr.addDeprecated(
      "Standard.bufferCycleAcrossWindows",
      "removed: :bnext and :bprev now show every buffer in the active window",
    )

proc buildConfig(toml: TomlValueRef, vr: var ValidationResult): EditorConfig =
  ## The config `toml` sets, with integrated validation. Invalid values are
  ## skipped (keeping defaults) and recorded in `vr`. The Matter grammars are
  ## left to `loadMatterGrammarFiles`.
  result = newEditorConfig()
  let config = result

  checkUnknownKeys(toml.getTable(), KnownTopLevelSections, "", vr)
  let mergeStatusLine = takeStatusLineMerge(toml, vr)
  dropBufferCycleAcrossWindows(toml, vr)

  # Load each top-level {.cfgSection.} section (validation integrated into
  # loading). This single macro call expands to the per-section
  # `if toml.hasKey(...)` dispatch derived from EditorConfig's fields, so it
  # stays in sync with the type automatically. Sections with no {.cfgSection.}
  # (Theme, Lsp, Debug, KeyMapping, QuickRun, Hook, CommandAliases,
  # ShellCommands, DisabledCommandAliases, Filetype) and the nested [StartUp.*]
  # sections are handled by hand below.
  generateSectionLoaders(toml, config, vr, EditorConfig)
  validatePickerIgnore(config.picker.ignore, vr)
  if parseLeader(config.standard.leader).len == 0:
    vr.addError(
      "Standard.leader", config.standard.leader, "valid key (e.g. \"Space\", \",\")"
    )
    config.standard.leader = DefaultLeader
  if mergeStatusLine:
    # A merged status line was the bottom windows' only one.
    config.statusLine.multipleStatusLine = false

  if expectTable(toml, "Theme", vr):
    loadThemeConfig(toml["Theme"].getTable(), config.theme, vr)

  if expectTable(toml, "StartUp", vr):
    let startUpTable = toml["StartUp"].getTable()
    checkUnknownKeys(startUpTable, StartUpSubSectionNames, "StartUp", vr)
    if expectTable(startUpTable, "FileOpen", vr, "StartUp"):
      loadStartUpFileOpenConfig(
        startUpTable["FileOpen"].getTable(), config.startUpFileOpen, vr
      )
    if expectTable(startUpTable, "FileTree", vr, "StartUp"):
      loadStartUpFileTreeConfig(
        startUpTable["FileTree"].getTable(), config.startUpFileTree, vr
      )

  if expectTable(toml, "Lsp", vr):
    loadLspConfig(toml["Lsp"].getTable(), config.lsp, vr)

  if expectTable(toml, "Debug", vr):
    loadDebugConfig(toml["Debug"].getTable(), config.debug, vr)

  if expectTable(toml, "KeyMapping", vr):
    loadKeyMappingConfig(toml["KeyMapping"].getTable(), config.keyMapping, vr)

  if expectTable(toml, "CommandAliases", vr):
    loadCommandAliasesConfig(
      toml["CommandAliases"].getTable(), config.commandAliases, vr
    )

  if expectTable(toml, "ShellCommands", vr):
    loadShellCommandsConfig(toml["ShellCommands"].getTable(), config.shellCommands, vr)

  if expectTable(toml, QuickRunSectionName, vr):
    loadQuickRunConfig(toml[QuickRunSectionName].getTable(), config.quickRun, vr)

  if expectTable(toml, "Hook", vr):
    loadHookConfig(toml["Hook"].getTable(), config.hooks, vr)

  if expectTable(toml, "DisabledCommandAliases", vr):
    loadDisabledCommandAliasesConfig(
      toml["DisabledCommandAliases"].getTable(), config.disabledCommandAliases, vr
    )

  if expectTable(toml, FiletypeSectionName, vr):
    loadFiletypeConfig(
      toml[FiletypeSectionName].getTable(),
      config.filetype,
      config.filetypeExtensions,
      vr,
    )

proc parseConfig(path, content: string, toml: var TomlValueRef): string =
  ## Why `content` does not parse, or "" with it parsed into `toml`.
  try:
    toml = parseTomlText(content, path)
  except CatchableError as e:
    return "Failed to parse config file: " & e.msg

proc loadConfigFromToml*(
    path: string
): Result[(EditorConfig, ValidationResult), string] =
  ## Load configuration from the TOML file at `path`: the defaults when it is
  ## missing, an error when it cannot be read or parsed.
  var reader = initSourceReader()
  let (state, content) = reader.read(path, cfrConfig)
  var vr = newValidationResult()
  if state == fsMissing:
    return Result[(EditorConfig, ValidationResult), string].ok((newEditorConfig(), vr))
  if content.isNone:
    return Result[(EditorConfig, ValidationResult), string].err(
      "Failed to read config file: " & path
    )
  var toml: TomlValueRef
  let failure = parseConfig(path, content.get, toml)
  if failure.len > 0:
    return Result[(EditorConfig, ValidationResult), string].err(failure)
  var config = buildConfig(toml, vr)
  when defined(moe.matter) or defined(features.moe.matter):
    var grammarVr = newValidationResult()
    loadMatterGrammarFiles(path, config.highlight, grammarVr, vr, reader)
    vr.errors.add grammarVr.errors
  Result[(EditorConfig, ValidationResult), string].ok((config, vr))

type LoadedConfig* = object
  config*: EditorConfig ## Its theme is the setting of the one read.
  issues*: array[ConfigFileRole, ValidationResult]
    ## What was wrong with the files of each role.
  sources*: ConfigSources ## The files read, and those in use if adopted.
  error*: string
    ## Why moerc.toml failed to load, with nothing in use to keep; `config` is
    ## then the defaults. Among the moerc.toml issues too.

const IssueOrder = [cfrConfig, cfrGrammar, cfrKeyMapping, cfrTheme]
  ## As the files are read at startup.

proc issuesOf*(loaded: LoadedConfig, roles: set[ConfigFileRole]): ValidationResult =
  ## The issues of the files of `roles`.
  result = newValidationResult()
  for role in IssueOrder:
    if role in roles:
      result.errors.add loaded.issues[role].errors

proc vr*(loaded: LoadedConfig): ValidationResult =
  ## Every issue, as reported at startup.
  loaded.issuesOf({ConfigFileRole.low .. ConfigFileRole.high})

proc loadKept(path, content: string): EditorConfig =
  ## The config from content that loaded before, or that moe wrote and parsed
  ## back. Its issues were reported when it did.
  var quiet = newValidationResult()
  var toml: TomlValueRef
  discard parseConfig(path, content, toml)
  buildConfig(toml, quiet)

proc configText*(config: EditorConfig): string =
  ## `config` as a moerc.toml.
  var lines: seq[string] = @[]

  # Serialize every {.cfgSection.} section of EditorConfig (in field-declaration
  # order). This single macro call expands to one `appendXxxToml`-equivalent per
  # section, derived from the type, so it cannot drift from the loader dispatch
  # above. Sections without {.cfgSection.} are appended by hand afterwards.
  generateSectionSerializers(lines, config, EditorConfig)

  appendThemeToml(lines, config.theme)
  appendLspToml(lines, config.lsp)
  appendKeyMappingToml(lines, config.keyMapping)
  appendDebugToml(lines, config.debug)
  appendCommandAliasesToml(lines, config.commandAliases)
  appendShellCommandsToml(lines, config.shellCommands)
  appendDisabledCommandAliasesToml(lines, config.disabledCommandAliases)
  appendQuickRunToml(lines, config.quickRun)
  appendHookToml(lines, config.hooks)
  appendFiletypeToml(lines, config.filetype, config.filetypeExtensions)

  lines.join("\n")

proc loadConfigSources*(prior = ConfigSources(), followConfig = true): LoadedConfig =
  ## Load configuration from the default location, and the optional
  ## dedicated keymap file (keybindings.toml).
  ## A file that fails to load, or a moerc.toml emptied or gone, loads from
  ## the content `prior`, the sources in use, has for it. Puts nothing in use.
  ##
  ## The theme read is the one in use in `prior` while moerc.toml's [Theme]
  ## stays as `prior` took it, so one `:theme` picked stays; else the one
  ## moerc.toml names. With `followConfig` false, as for an editor given its
  ## config, it is the one in use, which counts as taken from moerc.toml.
  var reader = initSourceReader(prior)
  for role in ConfigFileRole:
    result.issues[role] = newValidationResult()
  let found = reader.searchSource(ConfigFileName, cfrConfig)
  let kept = prior.config.content
  var failure = ""
  var toml: TomlValueRef = nil
  if found.state in {fsEmpty, fsContent} and not (
    found.state == fsEmpty and kept.isSome
  ):
    failure = parseConfig(found.path, found.content.get, toml)
  elif found.state == fsUnreadable:
    failure = "Failed to read config file: " & found.path

  let fresh = failure.len == 0 and not toml.isNil
  if fresh:
    result.config = buildConfig(toml, result.issues[cfrConfig])
    reader.next.config = InUseFile(path: found.path, content: found.content)
  elif kept.isSome:
    # Being edited or written again: the settings in use stay. The file in use
    # is the one the search found, as the next start loads, so that it is the
    # one watched, opened and saved to; one gone keeps its place.
    if failure.len > 0:
      result.issues[cfrConfig].addLoadFailure("config", "", failure)
    result.config = loadKept(prior.config.path, kept.get)
    reader.next.config = InUseFile(
      path: if found.path.len > 0: found.path else: prior.config.path, content: kept
    )
  else:
    result.config = newEditorConfig()
    if failure.len > 0:
      result.error = failure
      result.issues[cfrConfig].addLoadFailure("config", "", failure)
      reader.next.config = InUseFile(path: found.path)

  # Settings in use stay while moerc.toml has nothing new, and those of an
  # editor given its config never came from it.
  reader.next.savedSettings =
    if not followConfig or
        (prior.themeSetting.isSome and (not fresh or found.content == kept)):
      prior.savedSettings
    else:
      some(
        SavedSettings(
          content: some(reader.next.config.content.get("")),
          settings: configText(result.config),
        )
      )

  if not fresh:
    reader.next.emptied = prior.emptied

  let configDir = reader.next.configDir
  when defined(moe.matter) or defined(features.moe.matter):
    var entryIssues = newValidationResult()
    loadMatterGrammarFiles(
      configDir / ConfigFileName,
      result.config.highlight,
      result.issues[cfrGrammar],
      entryIssues,
      reader,
    )
    # Those of a moerc.toml kept were reported when it loaded.
    if fresh:
      result.issues[cfrConfig].errors.add entryIssues.errors
  loadKeyMappingFile(result.config.keyFileMapping, result.issues[cfrKeyMapping], reader)

  reader.next.configTheme = result.config.theme
  if prior.themeSetting.isSome:
    if not followConfig:
      result.config.theme = prior.themeSetting.get
      reader.next.configTheme = result.config.theme
    else:
      # Only its content changes moerc.toml's [Theme]: one failing with
      # nothing to keep loads the defaults'.
      if reader.next.config.content == prior.config.content:
        reader.next.configTheme = prior.configTheme
      if reader.next.configTheme == prior.configTheme:
        result.config.theme = prior.themeSetting.get
  loadThemeSource(result.config.theme, configDir, result.issues[cfrTheme], reader)
  result.sources = reader.next
  result.sources.fromLoad = true

proc loadConfig*(): Result[(EditorConfig, ValidationResult), string] =
  ## `loadConfigSources`, dropping the files read. The theme is left to the
  ## editor given the config, which reads it again.
  let loaded = loadConfigSources()
  if loaded.error.len > 0:
    return Result[(EditorConfig, ValidationResult), string].err(loaded.error)
  Result[(EditorConfig, ValidationResult), string].ok(
    (loaded.config, loaded.issuesOf({cfrConfig, cfrGrammar, cfrKeyMapping}))
  )

type OwnWrite* = tuple[path: string, role: ConfigFileRole, content: string]

type OutsideSettings* = object
  ## A moerc.toml holding other settings than moe loaded from it or saved.
  content*: string ## The file, whether its settings are valid or not.
  base: string ## The settings moe had then, as `configText`.

proc savesUnnamedTheme(config: EditorConfig): bool =
  ## Whether a save is to put the edited colors of a theme `config` does not
  ## name in a file, and name that.
  config.theme == ThemeConfig(kind: tkConfig) and themeInUse.kind == tkConfig and
    themeColorsEdited()

proc readOutsideSettings*(
    path: string,
    saved: Option[SavedSettings],
    config: EditorConfig,
    emptied = none(string),
): Result[Option[OutsideSettings], string] =
  ## What the moerc.toml at `path` holds by now if it changed since `saved`, or
  ## why it cannot be kept with the settings of `config` on top. None for one
  ## that is gone or empty, or that cannot be read, which writing it tells. One
  ## that a failed save left empty counts as holding `emptied`, what it had
  ## before.
  type Outside = Result[Option[OutsideSettings], string]
  let
    read = readStamped(path)
    content =
      if read.stamp.state == fsEmpty:
        emptied.get("")
      else:
        read.content.get("")
  if saved.isNone or content.strip.len == 0 or saved.get.content == some(content):
    return Outside.ok(none(OutsideSettings))
  var toml, again: TomlValueRef
  let failure = parseConfig(path, content, toml)
  if failure.len > 0:
    return Outside.err(failure)
  let outside = OutsideSettings(content: content, base: saved.get.settings)
  if configText(config) == outside.base and not config.savesUnnamedTheme:
    # Nothing to put on top, so the file is written as it is.
    return Outside.ok(some(outside))
  let loss = parsingLoss(content)
  if loss.len > 0:
    return Outside.err(loss)
  if parseConfig(path, tomlText(toml), again).len > 0 or not sameValue(again, toml):
    return Outside.err("Cannot write back what changed in the file")
  Outside.ok(some(outside))

proc mergedText(outside: OutsideSettings, config: EditorConfig, path: string): string =
  ## The file of `outside` with the settings changed in `config` on top: as it
  ## is, comments and all, when that changes nothing.
  let
    disk = parseTomlText(outside.content, path)
    before = tomlText(disk)
  mergeChanges(
    disk, parseTomlText(outside.base, path), parseTomlText(configText(config), path)
  )
  result = tomlText(disk)
  if result == before:
    result = outside.content

proc holdsSettingsOf*(content, path: string, config: EditorConfig): bool =
  ## Whether loading `content` gives the settings of `config`, with nothing to
  ## report.
  try:
    var issues = newValidationResult()
    let loaded = buildConfig(parseTomlText(content, path), issues)
    issues.errors.len == 0 and configText(loaded) == configText(config)
  except CatchableError:
    false

proc isSameTheme(a, b: ThemeConfig, configDir: string): bool =
  ## Whether `a` and `b` name the same theme, however its path is spelled.
  a.kind == b.kind and
    resolveThemePath(a.path, configDir) == resolveThemePath(b.path, configDir)

proc contentFor(
    config: EditorConfig, path: string, outside: Option[OutsideSettings]
): tuple[text: string, namesTheme: bool] =
  ## What a save of `config` to `path` writes, and whether that has the theme
  ## setting of `config`, not one `outside` has. Raises if it does not parse.
  result = (configText(config), true)
  if outside.isSome:
    result.text = outside.get.mergedText(config, path)
    var quiet = newValidationResult()
    result.namesTheme = isSameTheme(
      buildConfig(parseTomlText(result.text, path), quiet).theme,
      config.theme,
      absoluteName(path).parentDir,
    )

proc saveThemeInUse(path: string, written: var seq[OwnWrite]): string =
  ## Write the colors to `path`, the theme file in use from then on. Why it
  ## failed, or "".
  let content = writeThemeToml(themeColors, path, themeSource)
  if content.isErr:
    return content.error
  written.add (path, cfrTheme, content.get)
  themeFileColors = some(themeColors)
  themeSource = themeSource.sourceFor(themeColors)
  themeInUse = ThemeConfig(kind: tkConfig, path: path)

proc homeRelative(path: string): string =
  ## `path` with the home dir as `~`, if it is in there.
  result = path
  let home = getHomeDir()
  if home.isAbsolute and path.startsWith(home):
    let short = "~" / path[home.len .. ^1]
    if expandTilde(short) == path:
      result = short

proc saveUnnamedTheme(
    config: EditorConfig, configDir: string, written: var seq[OwnWrite]
): string =
  ## Save the edited colors of a theme `config` does not name to its file, and
  ## name that from then on: the next start may otherwise choose another. Why it
  ## failed, or "".
  var path, name: string
  if themeInUse.path.len > 0:
    path = themeInUse.path
    name = PreviousThemePath
  else:
    path = configDir / "themes" / DefaultThemeFileName
    name = homeRelative(path)
    # Never read, so it is the user's own.
    if fileExists(path) or symlinkExists(path):
      return name & " already exists; set [Theme] path to it, or rename it"
  result = saveThemeInUse(path, written)
  if result.len == 0:
    config.theme.path = name

proc undoUnnamedTheme(
    config: EditorConfig, before: ThemeSnapshot, written: var seq[OwnWrite]
) =
  ## Take back a default theme `saveUnnamedTheme` saved to a new file, when no
  ## moerc.toml was written to name it: left there, it would pass for the
  ## user's own at the next start and refuse further saves.
  let path = themeInUse.path
  if not tryRemoveFile(path):
    # Still there, so it stays named for the rest of the session.
    return
  for i in countdown(written.high, 0):
    if written[i].path == path:
      written.delete(i)
  restoreTheme(before)
  config.theme.path = ""

proc writeConfigToml(
    config: EditorConfig,
    path: string,
    written: var seq[OwnWrite],
    outside: Option[OutsideSettings],
): Result[bool, string] =
  ## Write moerc.toml alone. Whether it has the theme setting of `config`.
  let configDir = absoluteName(path).parentDir
  try:
    let (content, namesTheme) = config.contentFor(path, outside)

    # A save never creates a theme file outside a moe config dir: a missing one
    # there, relative or not, is refused before anything is written, as edited
    # colors would create it. Pre-existing paths stay permissive.
    if namesTheme and config.theme.kind == tkConfig and config.theme.path.len > 0 and
        not fileExists(resolveThemePath(config.theme.path, configDir)) and
        not isThemePathAllowed(resolveThemePath(config.theme.path, configDir)):
      return Result[bool, string].err(
        "Theme.path outside moe config dir: " & config.theme.path
      )

    # Ensure directory exists
    let dir = parentDir(path)
    if not dirExists(dir):
      try:
        createDir(dir)
      except CatchableError as e:
        return Result[bool, string].err("Failed to create directory: " & e.msg)

    let saved = writeOrRestore(path, content)
    if saved.isErr:
      return Result[bool, string].err("Failed to write config file: " & saved.error)
    # What a broken moerc.toml loads from later, so only one that parses.
    var toml: TomlValueRef
    if parseConfig(path, content, toml).len == 0:
      written.add (path, cfrConfig, content)
    Result[bool, string].ok(namesTheme)
  except CatchableError as e:
    Result[bool, string].err("Failed to write config file: " & e.msg)

proc saveConfigToToml*(
    config: EditorConfig,
    path: string,
    written: var seq[OwnWrite],
    outside = none(OutsideSettings),
): Result[void, string] =
  ## Save configuration to a TOML file, and the theme file if its colors were
  ## edited. Of the settings `outside` has, only those changed in moe are
  ## replaced. Each file written, even by a save that fails, goes in `written`;
  ## a moerc.toml that does not parse back is left out, so that the next check
  ## reads it and says so. A theme not named, edited, is saved to a file that
  ## `config` names from then on, unless a theme setting of `outside` stays.
  # Absolute, as a theme path is resolved against it to tell where it is.
  let configDir = absoluteName(path).parentDir
  # Before moerc.toml, which is to name it only once it is there.
  let themeBefore = snapshotTheme()
  var
    themeFailure = ""
    createdTheme = false
  if config.savesUnnamedTheme:
    let keepsTheme =
      try:
        config.contentFor(path, outside).namesTheme
      except CatchableError as e:
        return Result[void, string].err("Failed to write config file: " & e.msg)
    if not keepsTheme:
      themeFailure = "[Theme] in " & homeRelative(path) & " was changed outside moe"
    else:
      let isDefault = themeInUse.path.len == 0
      themeFailure = config.saveUnnamedTheme(configDir, written)
      createdTheme = isDefault and themeFailure.len == 0

  let saved = config.writeConfigToml(path, written, outside)
  if saved.isErr:
    if createdTheme:
      config.undoUnnamedTheme(themeBefore, written)
    return Result[void, string].err(saved.error)
  # Whether the file names the theme in use, and so one missing matters.
  let namesTheme = saved.get

  if themeFailure.len > 0:
    return Result[void, string].err(themeFailure)

  # Colors go back only to the file they came from, never to one that did not
  # load. An unchanged theme is left alone so a save that only touches other
  # settings preserves the file's comments, formatting and outside edits; its
  # file is written again when gone.
  if config.theme.kind == tkConfig and config.theme.path.len > 0:
    let
      themePath = resolveThemePath(config.theme.path, configDir)
      isMissing = not fileExists(themePath)
      drawn =
        themeFileColors.isSome and
        themeInUse == ThemeConfig(kind: tkConfig, path: themePath)
    if themeColorsEdited() and not drawn:
      return Result[void, string].err(
        "Theme colors not saved: they are not those of " & themePath
      )
    elif themeColorsEdited() and isMissing and not namesTheme:
      return Result[void, string].err(
        "Theme colors not saved: " & themePath & " is gone, and the file names " &
          "another theme"
      )
    elif themeColorsEdited() or
        (drawn and isMissing and namesTheme and canCreateTheme(config.theme.path)):
      let failure = saveThemeInUse(themePath, written)
      if failure.len > 0:
        return Result[void, string].err(failure)

  return Result[void, string].ok()

proc saveConfigToToml*(config: EditorConfig, path: string): Result[void, string] =
  var written: seq[OwnWrite]
  saveConfigToToml(config, path, written)

proc saveConfig*(
    config: EditorConfig, sources: ConfigSources, written: var seq[OwnWrite]
): Result[void, string] =
  ## Save configuration to the config file `sources` has in use.
  saveConfigToToml(config, sources.configFilePath, written)

proc saveConfig*(config: EditorConfig, sources: ConfigSources): Result[void, string] =
  ## Save configuration to the config file `sources` has in use.
  var written: seq[OwnWrite]
  saveConfig(config, sources, written)
