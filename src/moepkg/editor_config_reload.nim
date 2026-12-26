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

## Live config reload: apply a freshly loaded `EditorConfig` to the running
## editor (display, search, color, LSP, theme, mouse, notification, key-router
## settings) and poll the config file for external changes.

import std/[monotimes, options, times]

import
  types/editor_types,
  editor_notify,
  editor_lsp,
  editor_init,
  editor_mode,
  git_cache,
  color,
  highlight,
  highlight_config,
  config_loader,
  config_sources,
  sidebar,
  logger,
  registers,
  key_router,
  lsp_integration

import buffer/highlight
from key_bindings import setLeader

when defined(moe.matter) or defined(features.moe.matter):
  import syntax/matter_backend

export HighlightBackend

proc setHighlightBackend*(e: Editor, backend: HighlightBackend) =
  ## Select the highlighter for all current and future editor buffers without
  ## loading or writing a configuration file. Existing syntax caches are
  ## invalidated and rebuilt by the normal frame/updateHighlight path; semantic
  ## and diagnostic overlays are preserved. The requested default is stored in
  ## e.config, so a later config reload can replace it in the usual way.
  ## Matter still requires compile-time enablement; Diff/Log remain builtin.
  e.config.highlight.backend = backend
  for buffer in e.buffers:
    buffer.setHighlightBackend(backend)

proc setMatterGrammar*(
    e: Editor,
    language: SourceLanguage,
    grammar: string,
    path = "grammar.tmLanguage.json",
) =
  ## Opt current and future editor buffers into Matter by supplying a TextMate
  ## grammar. The content is kept in memory and is never written to moerc.toml.
  ## Invalid grammar input raises a catchable error without changing the editor.
  when defined(moe.matter) or defined(features.moe.matter):
    let grammars =
      e.config.highlight.matterGrammarSet.withMatterGrammar(language, grammar, path)
    e.config.highlight.matterGrammarSet = grammars
    e.config.highlight.backend = hbMatter
    for buffer in e.buffers:
      buffer.setMatterGrammarSet(grammars)
      buffer.setHighlightBackend(hbMatter)
  else:
    discard e
    discard language
    discard grammar
    discard path
    raise newException(
      TextMateGrammarError, "Matter support is not enabled at compile time"
    )

proc applyConfigSettings*(e: Editor, newConfig: EditorConfig) =
  ## Apply configuration settings to the editor.
  ## `newConfig` is copied into `e.config` in place, so all holders stay current.
  ## Other runtime state still needs manual apply.

  # Update search settings
  e.state.input.search.ignorecase = newConfig.standard.ignorecase
  e.state.input.search.smartcase = newConfig.standard.smartcase
  e.state.input.search.incsearch = newConfig.standard.incrementalSearch

  # Update timing intervals
  e.state.timing.gitDiffUpdateInterval = newConfig.git.updateInterval
  e.state.git.setGitDiffRefreshInterval(newConfig.git.updateInterval.int64)

  # Update color mode with fallback
  let requestedColorMode =
    case newConfig.standard.colorMode
    of cm8color: cmk8color
    of cm16color: cmk16color
    of cm256color: cmk256color
    of cm24bit: cmk24bit
    of cmNone: cmkNone
  globalColorMode = applyColorModeFallback(requestedColorMode)

  e.state.registers.followClipboardConfig(newConfig.clipboard)

  # Update reserved words and the highlight line-length cap on all buffers
  for buf in e.buffers:
    applyHighlightConfig(buf, newConfig)

  # Theme colors derive from [Theme] alone. Rereading on every apply would drop
  # colors edited in the Config view but not yet saved.
  if e.state.timing.configSources.themeSetting != some(newConfig.theme):
    var ignored = newValidationResult()
    e.state.timing.configSources.putThemeInUse(newConfig.theme, ignored)

  # Files opened from now on detect their language through it.
  setFiletypeExtensions(newConfig.filetypeExtensions)

  # Update sidebar bookmark marker
  setBookmarkMarker(newConfig.standard.bookmarkMarker)

  # Update LSP enable/disable. On a runtime enabled->disabled transition, shut
  # the servers down rather than leaving them running: poll() is gated on
  # `enabled`, so a still-running server could otherwise block forever on a
  # server-initiated request (e.g. workspace/applyEdit) whose event would never
  # be drained or answered.
  let lspWasEnabled = e.lsp.enabled
  e.lsp.setEnabled(newConfig.lsp.enable)
  if lspWasEnabled and not newConfig.lsp.enable:
    e.lsp.shutdown()
  e.lsp.service.setRequestTimeout(newConfig.lsp.timeout)

  # Update mouse capture in the owning frontend.
  e.state.requestMouseCapture(newConfig.standard.mouse)

  # Update notification popup settings
  e.state.notificationPopup.timeoutMs = newConfig.notification.popupTimeoutMs
  e.state.notificationPopup.maxVisible = newConfig.notification.popupMaxVisible
  e.state.notificationPopup.maxWidth = newConfig.notification.popupMaxWidth
  e.state.notificationPopup.showBorder = newConfig.notification.popupBorder
  case newConfig.notification.popupPosition
  of "topRight":
    e.state.notificationPopup.position = nppTopRight
  of "topLeft":
    e.state.notificationPopup.position = nppTopLeft
  of "bottomLeft":
    e.state.notificationPopup.position = nppBottomLeft
  else:
    e.state.notificationPopup.position = nppBottomRight

  # Propagate timeout policy to the key router so live reload and
  # config-mode edits take effect for runtime-mapping timeouts.
  e.keyRouter.updatePolicy(
    TimeoutPolicy(timeoutlen: newConfig.standard.timeoutlen, enabled: true)
  )
  e.keyBindingRegistry.setLeader(newConfig.standard.leader)

  if newConfig != e.config:
    e.config[] = newConfig[]
  e.enforceModePolicy()

  # Re-apply [Lsp.<lang>] entries so live reload / :lspRestart pick up server
  # command/args/trace/rust-analyzer edits. Already-running workers keep
  # their old command until they restart (out of scope here).
  e.applyLspServerConfigs()

  # Needs the path-to-language map set just above.
  e.clearDisabledLspState()

proc applyPendingConfigEdit*(e: Editor, win: EditorWindow) =
  ## Apply a value changed in the Config viewer of `win`, if one still waits.
  if win.modeState.kind == mskConfig and win.modeState.config.pendingApply:
    e.applyConfigSettings(e.config)
    win.modeState.config.pendingApply = false

proc watchConfigSources*(e: Editor) =
  ## Watch the files the config would be loaded from now, for an editor whose
  ## config was not loaded with them. The theme watched is the one in use, as
  ## it was read for its colors: an edit since then is a change.
  let inUse = e.state.timing.configSources
  var watched = loadConfigSources(inUse, followConfig = false).sources
  watched.replaceRole(cfrTheme, inUse)
  e.state.timing.configSources = watched

proc themeKind(sources: ConfigSources): Option[ThemeKind] =
  if sources.themeSetting.isSome:
    some(sources.themeSetting.get.kind)
  else:
    none(ThemeKind)

proc adopt(e: Editor, loaded: LoadedConfig) =
  ## Put in use what differs between `loaded` and the config in use, and
  ## report the issues of the files that changed. moerc.toml changing applies
  ## the whole config; else only the mappings, the grammars or the theme that
  ## changed are applied, so settings changed in the session, such as `:set`
  ## and `:nmap`, stay.
  const reloaded = "Configuration reloaded"
  let inUse = e.state.timing.configSources
  var vr = loaded.issuesOf(changedRoles(inUse, loaded.sources))
  if loaded.error.len > 0:
    logError("editor", "Failed to reload config: " & loaded.error)
  # Before the theme: a relative path is taken from the config dir. The theme
  # it names counts as in use already, for applyConfigSettings.
  e.state.timing.configSources = loaded.sources
  # By content, not path: one that fails with nothing to keep records only
  # its path, and changes nothing in use.
  let configChanged = loaded.sources.config.content != inUse.config.content
  var applied = false

  if configChanged:
    var newConfig = loaded.config
    e.applyConfigSettings(newConfig)
    # Command aliases/shell commands are declarative: rebuild them from the
    # reloaded config (this drops session add/removeCommandAlias changes).
    # Before the mappings, which are compared by what their `:` commands run.
    e.commandConfig.applyCommandConfig(newConfig, e.commandLineParser)
    # Keybindings are declarative too: the TOML config is authoritative, so reset
    # the user mapping layer and re-apply it (this drops session `:nmap`
    # mappings). Done here (file-change-triggered) rather than in
    # applyConfigSettings, which also runs on every keystroke in Config mode.
    e.keyBindingRegistry.reapplyKeyMappings(
      newConfig.keyMapping, vr, newConfig.keyFileMapping, e.commandLineParser
    )
    applied = true
  else:
    if loaded.sources.keyMapping.content != inUse.keyMapping.content:
      e.config.keyFileMapping = loaded.config.keyFileMapping
      e.keyBindingRegistry.reapplyKeyMappings(
        e.config.keyMapping, vr, e.config.keyFileMapping, e.commandLineParser
      )
      applied = true
    if loaded.sources.grammars != inUse.grammars:
      when defined(moe.matter) or defined(features.moe.matter):
        e.config.highlight.matterGrammarSet = loaded.config.highlight.matterGrammarSet
        for buf in e.buffers:
          applyHighlightConfig(buf, e.config)
      applied = true

  # The VS Code theme is not watched, so it is read again with the config.
  if loaded.sources.theme != inUse.theme or loaded.sources.themeKind != inUse.themeKind or
      (configChanged and loaded.config.theme.kind == tkVscode):
    e.config.theme = loaded.config.theme
    useThemeSource(e.config.theme, e.state.timing.configSources, vr)
    applied = true
  elif loaded.sources.awaitsSeed(loaded.config.theme):
    # A broken default theme file since deleted has the same path and no content
    # before and after, but is to be created again.
    e.config.theme = loaded.config.theme
    useThemeSource(e.config.theme, e.state.timing.configSources, vr)
    if e.state.timing.configSources.theme.content.isSome:
      applied = true

  if not applied:
    # Nothing new loaded: only what is wrong.
    discard e.reportConfigIssues(vr)
  # Applied even with issues: they name only what was left out.
  elif not e.reportConfigIssues(vr, lead = reloaded):
    e.state.statusMessage = reloaded

proc maybeReloadConfig*(e: Editor) =
  ## Reload the config if:
  ##   - liveReloadOfConf is enabled in config
  ##   - Enough time has passed since last check (debouncing)
  ##   - A file the config is read from has changed: moerc.toml,
  ##     keybindings.toml, the theme in use or a Matter grammar

  # The files stay as read meanwhile, so edits made while off are picked up
  # once it is turned on.
  if not e.config.standard.liveReloadOfConf:
    return

  let now = getMonoTime()
  let elapsed = now - e.state.timing.lastConfigCheck
  let threshold = initDuration(milliseconds = e.state.timing.configCheckInterval)

  if elapsed < threshold:
    return

  e.state.timing.lastConfigCheck = now

  if not e.state.timing.configSources.fromLoad:
    e.watchConfigSources()
    return

  let changed = checkSources(e.state.timing.configSources)
  if changed.len == 0:
    return
  logInfo("editor", "Config file modified, reloading: " & changed[0])

  let loaded = loadConfigSources(e.state.timing.configSources)
  if e.state.timing.configSources.deferGone(loaded.sources):
    return
  e.adopt(loaded)
  # The theme and the settings change what every frame looks like.
  e.state.redraw.request(rrReload)
