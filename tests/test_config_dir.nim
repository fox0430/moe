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

## Where moe keeps its own files.

import std/[os, unittest]

import pkg/results

import ../src/moepkg/[config_dir, persist, search_utils]

template withEnv(name, value: string, body: untyped) =
  let had = existsEnv(name)
  let saved = getEnv(name)
  putEnv(name, value)
  try:
    body
  finally:
    if had:
      putEnv(name, saved)
    else:
      delEnv(name)

suite "moeCacheDir":
  test "it is under XDG_CACHE_HOME":
    withEnv("XDG_CACHE_HOME", "/somewhere/cache"):
      check moeCacheDir() == "/somewhere/cache/moe"

  test "without XDG_CACHE_HOME it is under ~/.cache, on macOS too":
    withEnv("HOME", "/home/someone"):
      withEnv("XDG_CACHE_HOME", ""):
        delEnv("XDG_CACHE_HOME")
        check moeCacheDir() == "/home/someone/.cache/moe"

  test "an empty or relative XDG_CACHE_HOME is ignored":
    withEnv("HOME", "/home/someone"):
      for value in ["", "relative"]:
        withEnv("XDG_CACHE_HOME", value):
          check moeCacheDir() == "/home/someone/.cache/moe"

suite "moeStateDir":
  test "it is under XDG_STATE_HOME":
    withEnv("XDG_STATE_HOME", "/somewhere/state"):
      check moeStateDir() == "/somewhere/state/moe"

  test "an unset, empty or relative XDG_STATE_HOME means ~/.local/state":
    withEnv("HOME", "/home/someone"):
      withEnv("XDG_STATE_HOME", ""):
        check moeStateDir() == "/home/someone/.local/state/moe"
        putEnv("XDG_STATE_HOME", "relative")
        check moeStateDir() == "/home/someone/.local/state/moe"
        delEnv("XDG_STATE_HOME")
        check moeStateDir() == "/home/someone/.local/state/moe"

suite "Files kept between sessions":
  test "the histories, positions and bookmarks are in the state dir":
    withEnv("XDG_CACHE_HOME", "/somewhere/cache"):
      withEnv("XDG_STATE_HOME", "/somewhere/state"):
        check getCommandHistoryPath().get.string ==
          "/somewhere/state/moe/command_history"
        check getSearchHistoryPath().get.string == "/somewhere/state/moe/search_history"
        check getLastSearchPath().get.string == "/somewhere/state/moe/last_search"
        check getCursorPositionsPath().get.string ==
          "/somewhere/state/moe/cursor_positions.json"
        check getBookmarksPath().get.string == "/somewhere/state/moe/bookmarks.json"
