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

## Writing moerc.toml so that one that cannot be written stays as it was.

import std/os

import pkg/results

proc writeUnbuffered(path, content: string) =
  ## `writeFile`, but a full disk raises: that is lost for what is still
  ## buffered as the file is closed.
  let f = open(path, fmWrite, bufSize = 0)
  defer:
    close(f)
  f.write(content)

proc writeOrRestore*(path, content: string): Result[void, string] =
  ## Write `content` to `path`, whose content the caller has in `<path>.bac`, and
  ## put that content back when it fails, or empty the file when that fails too:
  ## the caller keeps what the next save needs of it. The file is written
  ## itself, not replaced by another: that would lose its links, owner or ACL,
  ## and cannot be done over a mount point or in a read-only dir.
  type Written = Result[void, string]
  let isNew = not fileExists(path)
  var before: string
  try:
    if not isNew:
      before = readFile(path)
      # Changes nothing, but tells whether it can be written.
      close(open(path, fmAppend))
  except CatchableError as e:
    return Written.err(e.msg)
  try:
    writeUnbuffered(path, content)
    Written.ok()
  except CatchableError as e:
    var msg = e.msg
    try:
      if not isNew:
        writeUnbuffered(path, before)
      elif fileExists(path):
        # Not the symlink, if one led here.
        removeFile(expandFilename(path))
    except CatchableError:
      if not isNew:
        msg.add "; the previous content is in " & path & ".bac"
        # Not left cut, which would read as settings removed.
        var f: File
        if open(f, path, fmWrite):
          close(f)
    Written.err(msg)
