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

import ../src/moepkg/config_dir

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
