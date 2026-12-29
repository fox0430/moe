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

## The directories moe keeps its own files in.

import std/os

when defined(posix):
  import std/posix

proc absoluteHomeDir*(): string =
  ## The home dir. A relative HOME would point into the cwd, so the user
  ## database answers instead, or the root dir if that has no answer either.
  result = getHomeDir()
  if result.isAbsolute:
    return
  when defined(posix):
    let pw = getpwuid(getuid())
    if pw != nil and pw.pw_dir != nil:
      result = $pw.pw_dir
  if not result.isAbsolute:
    result = $DirSep

proc moeConfigDirs*(): seq[string] =
  ## The moe config dirs in search order: the XDG dir, then the home fallback.
  ## Never empty, and every one is absolute.
  let
    xdg = getConfigDir() / "moe"
    home = normalizedPath(absoluteHomeDir() / ".config" / "moe")
  # An empty or relative XDG_CONFIG_HOME is ignored, as the XDG spec says.
  # No `absolutePath`: it needs the cwd, which may have been deleted.
  if xdg.isAbsolute:
    result.add normalizedPath(xdg)
  if home notin result:
    result.add home

proc moeUserDir(xdgName, homeFallback: string): string =
  ## The moe dir under `$xdgName` when absolute, else under `homeFallback` of
  ## the home dir, macOS too; under `%LOCALAPPDATA%` on Windows.
  when defined(windows):
    let local = getEnv("LOCALAPPDATA")
    let base =
      if local.len > 0:
        local
      else:
        getHomeDir() / "AppData" / "Local"
    base / "moe"
  else:
    let xdg = getEnv(xdgName)
    if xdg.isAbsolute:
      normalizedPath(xdg / "moe")
    else:
      normalizedPath(absoluteHomeDir() / homeFallback / "moe")

proc moeCacheDir*(): string =
  ## `$XDG_CACHE_HOME/moe`, else `~/.cache/moe`. Not `getCacheDir`, which is
  ## `~/Library/Caches` on macOS.
  moeUserDir("XDG_CACHE_HOME", ".cache")

proc moeStateDir*(): string =
  ## `$XDG_STATE_HOME/moe`, else `~/.local/state/moe`: what is to outlive a
  ## cleared cache, such as the histories.
  moeUserDir("XDG_STATE_HOME", ".local" / "state")

const
  ConfigFileName* = "moerc.toml"
  KeyMappingFileName* = "keybindings.toml"

proc configFileCandidates*(name: string): seq[string] =
  ## Where `name` is looked for, in search order.
  for dir in moeConfigDirs():
    result.add dir / name

proc findConfigFile*(name: string): string =
  ## The first of `configFileCandidates` that exists, or "".
  for path in configFileCandidates(name):
    if fileExists(path):
      return path

proc resolveThemePath*(path, configDir: string): string =
  ## The file [Theme] `path` names: `~` expanded, and a relative path taken from
  ## `configDir`, the dir of the moerc.toml in use, as the Matter grammars are,
  ## so that no `:cd` moves it. The config keeps it as written, so a save
  ## writes it back so.
  result = expandTilde(path)
  if result.len > 0 and not result.isAbsolute:
    result = normalizedPath(configDir / result)
