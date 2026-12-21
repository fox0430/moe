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

## Config mode side effects (entry, exit, save, putConfigFile), split
## out of result_processor.nim.

import std/[options, os, sequtils]

import pkg/results

import
  ../[config_loader, config_mode, config_sources, editor, logger, types, viewer_mode]

import handler_result

type ConfigWriteError* = object
  backupFailed*: bool ## The copy of the old file failed, so nothing was written.
  configSaved*: bool ## moerc.toml was written: only the theme file failed.
  reason*: string

proc restrictLike(path, original: string) =
  ## Give `path`, created if missing, the permissions of `original` before it
  ## holds anything, as the settings may have a token.
  close(open(path, fmAppend))
  try:
    # Writable, for the next copy.
    setFilePermissions(path, getFilePermissions(original) + {fpUserWrite})
  except OSError as ex:
    # Another user's file, or a file system without permissions.
    logDebug("config", "Cannot set permissions of " & path & ": " & ex.msg)

proc writeConfigFile*(e: Editor, force = false): Result[string, ConfigWriteError] =
  ## Write the settings to the config file, backing up the one there first.
  ## The path written, or what failed. Settings changed in the file since it
  ## was read stay unless changed here too. With `force` the file is not looked
  ## at, which one that does not parse takes.
  let configPath = e.state.timing.configSources.configFilePath
  var outside = none(OutsideSettings)
  if not force:
    let read = readOutsideSettings(
      configPath, e.state.timing.configSources.savedSettings, e.config,
      e.state.timing.configSources.emptied,
    )
    if read.isErr:
      return
        err(ConfigWriteError(reason: read.error & " (add ! to overwrite the file)"))
    outside = read.get
  # One a failed save had to empty is what the backup is for.
  if statFile(configPath).state == fsContent:
    e.state.timing.configSources.emptied = none(string)
    let backupPath = configPath & ".bac"
    try:
      backupPath.restrictLike(configPath)
      copyFile(configPath, backupPath)
      # A full disk goes unnoticed when it only shows as the copy is closed.
      if not sameFileContent(configPath, backupPath):
        raise newException(IOError, "cannot write all of " & backupPath)
      logInfo("config", "Backed up existing config to: " & backupPath)
    except CatchableError as ex:
      logError("config", "Failed to backup config: " & ex.msg)
      return err(ConfigWriteError(backupFailed: true, reason: ex.msg))
  var written: seq[OwnWrite]
  let
    themeBefore = e.config.theme
    saveResult = saveConfigToToml(e.config, configPath, written, outside)
  # A forced save that fails too leaves what an earlier one had to empty.
  if statFile(configPath).state != fsEmpty:
    e.state.timing.configSources.emptied = none(string)
  elif outside.isSome:
    e.state.timing.configSources.emptied = some(outside.get.content)
  let saved = written.filterIt(it.role == cfrConfig)
  if saved.len > 0:
    e.state.timing.configSources.savedSettings = some(
      SavedSettings(
        settings: configText(e.config),
        content:
          if outside.isSome:
            none(string)
          else:
            some(saved[0].content),
      )
    )
  if e.config.theme != themeBefore:
    # The theme not named before is now a file named, which is watched.
    e.state.timing.configSources.themeSetting = some(e.config.theme)
    e.state.timing.configSources.resolvedTheme = some(e.config.theme)
    e.state.timing.configSources.theme = InUseFile(path: themeInUse.path)
  # Not a change to reload: that would drop session state such as `:nmap`.
  # Even a failed save may have written some of them.
  for (path, role, content) in written:
    # One written with settings not in use here is recorded as those in use, so
    # that whatever else it holds from now on is for a reload to load.
    let inUse =
      if role == cfrConfig and outside.isSome and
          not content.holdsSettingsOf(path, e.config):
        configText(e.config)
      else:
        content
    e.state.timing.configSources.recordWrite(path, role, inUse)
    if role == cfrConfig:
      # It holds [Theme] even when writing the theme fails: a theme it names is
      # written after it, and one not named before it, to be named only once
      # there.
      e.state.timing.configSources.configTheme = e.config.theme
  if saveResult.isErr:
    return err(
      ConfigWriteError(
        configSaved: written.anyIt(it.role == cfrConfig), reason: saveResult.error
      )
    )
  ok(configPath)

proc saveFailedMessage*(error: ConfigWriteError): string =
  ## Why saving the settings failed, as Config's `:w` says it.
  if error.backupFailed:
    return "Failed to backup config: " & error.reason
  result =
    if error.configSaved:
      "Config saved, but not the theme colors: " & error.reason
    else:
      "Failed to save config: " & error.reason
  logError("config", result)

proc processConfigResult*(e: Editor, r: HandlerResult): bool =
  ## Handle hrConfig* kinds (entry/exit, save, putConfigFile).
  ## Returns true to continue.
  case r.kind
  of hrConfig:
    if e.focusExistingViewerWindow(mskConfig):
      return true
    let configBuffer = newListingBuffer("")
    let enterResult = e.enterViewerMode(
      EditorMode.Config,
      ModeState(kind: mskConfig, config: newConfigModeState(e.config)),
      configBuffer,
      vpVSplit,
    )
    if enterResult.isErr:
      e.state.failCommand("Failed to open config: " & enterResult.error)
    return true
  of hrConfigQuit:
    e.leaveViewerMode(mskConfig)
    return true
  of hrConfigSaveConfig:
    let written = e.writeConfigFile()
    if written.isOk:
      e.state.statusMessage = "Config saved: " & written.get
      logInfo("config", "Config saved: " & written.get)
    else:
      e.state.failCommand(written.error.saveFailedMessage)
    return true
  of hrPutConfigFile:
    # Write current configuration to file (:putConfigFile)
    let written = e.writeConfigFile(r.forcePutConfig)
    if written.isOk:
      e.state.statusMessage = "Config written: " & written.get
      logInfo("config", "Config written: " & written.get)
    elif written.error.backupFailed:
      e.state.failCommand("Error: Failed to backup config: " & written.error.reason)
    elif written.error.configSaved:
      e.state.failCommand(written.error.saveFailedMessage)
    else:
      e.state.failCommand("Failed to write config: " & written.error.reason)
      logError("config", "Failed to write config: " & written.error.reason)
    return true
  else:
    return true # Not a config kind; caller misrouted (defensive)
