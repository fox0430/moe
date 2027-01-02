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

## File explorer (filer) state management
##
## This module provides the data structures and operations for the file explorer, a
## listing shown in Normal mode.

import std/[os, options, tables, times, strutils]

import pkg/results

import celina_backend as celina

import buffer/core, highlight, color, dir_scan, path_key, unicode_utils
import syntax/tokenizer

import types/filer_types
export filer_types

proc isDirectory*(entry: FileEntry): bool =
  ## Check if entry is effectively a directory (including symlinks to directories)
  isDirectoryLike(entry.kind, entry.targetKind)

proc refresh*(state: FilerState) =
  ## Refresh the file list from the current directory
  state.entries = @[]

  # Always add parent directory entry (except for root)
  if state.currentPath != "/":
    state.entries.add(
      FileEntry(
        name: "..",
        kind: fekDirectory,
        size: 0,
        modified: Time(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      )
    )

  state.entries.add(
    scanDirectory(state.currentPath, state.showHidden, skipOnStatError = true)
  )

proc newFilerState*(path: string): FilerState =
  ## Create a new FilerState for the given directory
  let normalizedPath = normalizedPath(absoluteName(expandTilde(path)))
  result = FilerState(currentPath: normalizedPath, showHidden: true)
  result.refresh()

proc rowOf*(state: FilerState, name: string): int =
  ## The row of the entry called `name`, the first one if there is none.
  for i, entry in state.entries:
    if entry.name == name:
      return i

func rowLeft*(old, now: openArray[string], row: int): int =
  ## The row in `now` of the name on `row` in `old`. When that is gone, the row
  ## in its place: of the first name after it that is left, else the last before.
  result = clamp(row, 0, max(0, now.high))
  if row notin 0 .. old.high:
    return
  var rowOf: Table[string, int]
  for i, name in now:
    rowOf[name] = i
  for i in countup(row, old.high):
    if old[i] in rowOf:
      return rowOf.getOrDefault(old[i])
  for i in countdown(row - 1, 0):
    if old[i] in rowOf:
      return rowOf.getOrDefault(old[i])

proc entryAt*(state: FilerState, row: int): Option[FileEntry] =
  ## The entry on `row` of the listing.
  if row in 0 .. state.entries.high:
    some(state.entries[row])
  else:
    none(FileEntry)

proc pathOf*(state: FilerState, entry: FileEntry): string =
  ## The full path of `entry`.
  if entry.name == "..":
    parentDir(state.currentPath)
  else:
    state.currentPath / entry.name

proc toggleHidden*(state: FilerState) =
  ## Toggle display of hidden files.
  state.showHidden = not state.showHidden
  state.refresh()

proc enterDirectory*(state: FilerState, path: string): bool =
  ## Enter a directory, returns true if successful
  let normalizedPath = normalizedPath(absoluteName(path))
  if dirExists(normalizedPath):
    state.currentPath = normalizedPath
    state.refresh()
    true
  else:
    false

proc deleteEntry*(state: FilerState, path: string): Result[void, string] =
  ## Delete the listed file or directory at `path`.
  for entry in state.entries:
    if entry.name == ".." or state.pathOf(entry) != path:
      continue
    try:
      if entry.kind == fekDirectory:
        # Remove directory recursively
        removeDir(path)
      else:
        # Remove file (or symlink)
        removeFile(path)
    except OSError as ex:
      return err(ex.msg)
    state.refresh()
    return ok()
  err("No longer listed")

proc formatFileSize(size: int64): string =
  ## Format file size in human-readable format
  if size < 1024:
    return $size & " B"
  elif size < 1024 * 1024:
    return $(size div 1024) & " KB"
  elif size < 1024 * 1024 * 1024:
    return $(size div (1024 * 1024)) & " MB"
  else:
    return $(size div (1024 * 1024 * 1024)) & " GB"

proc entryInfo*(e: FileEntry): string =
  ## Detailed information about a file or directory: its name, type, size and
  ## modification time.
  if e.name == "..":
    return "Parent directory"

  var info = sanitizeForDisplay(e.name)

  # File type
  case e.kind
  of fekFile:
    info.add(" [File]")
  of fekDirectory:
    info.add(" [Dir]")
  of fekSymlink:
    if e.targetKind == fekDirectory:
      info.add(" [Symlink->Dir]")
    else:
      info.add(" [Symlink->File]")

  # Size (only for files)
  if e.kind == fekFile or (e.kind == fekSymlink and e.targetKind == fekFile):
    info.add(" " & formatFileSize(e.size))

  # Executable flag
  if e.isExecutable:
    info.add(" [x]")

  # Modification time
  let timeStr = e.modified.format("yyyy-MM-dd HH:mm:ss")
  info.add(" " & timeStr)

  return info

proc pathToIcon*(entry: FileEntry): string =
  ## Get an emoji icon for a file entry based on its type and extension
  if entry.kind == fekDirectory or entry.targetKind == fekDirectory:
    return "📁 "

  if entry.isExecutable:
    return "🏃 "

  let filename = entry.name
  # Check for Dockerfile
  if filename == "Dockerfile" or filename.startsWith("Dockerfile."):
    return "🐳 "

  # Get extension
  let dotPos = filename.rfind('.')
  if dotPos < 0:
    return "📄 "

  let ext = filename[dotPos + 1 .. ^1].toLower()
  case ext
  of "nim": "👑 "
  of "nimble", "rpm", "deb": "📦 "
  of "py": "🐍 "
  of "ui", "glade": "🏠 "
  of "txt", "md", "rst": "📝 "
  of "cpp", "cxx", "hpp", "cc": "⧺ "
  of "c", "h": "🅒 "
  of "java": "🍵 "
  of "php": "🙈 "
  of "js", "json", "mjs", "cjs": "🙉 "
  of "ts", "tsx": "📘 "
  of "rs": "🦀 "
  of "go": "🐹 "
  of "html", "xhtml", "htm": "🏄 "
  of "css", "scss", "sass": "👚 "
  of "xml": "༕ "
  of "cfg", "ini", "conf": "🍳 "
  of "sh", "bash", "zsh", "fish": "🐚 "
  of "pdf", "doc", "docx", "odf", "ods", "odt": "🍞 "
  of "wav", "mp3", "ogg", "flac", "m4a": "🎼 "
  of "zip", "bz2", "xz", "gz", "tgz", "zst", "tar", "7z", "rar": "🚢 "
  of "exe", "bin", "elf": "🏃 "
  of "mp4", "webm", "avi", "mpeg", "mkv", "mov": "🎞 "
  of "patch", "diff": "💊 "
  of "lock": "🔒 "
  of "pem", "crt", "key": "🔏 "
  of "png", "jpeg", "jpg", "bmp", "gif", "svg", "webp", "ico": "🎨 "
  of "toml", "yaml", "yml": "⚙ "
  of "nix": "❄ "
  of "hs", "lhs": "λ "
  of "lua": "🌙 "
  of "rb": "💎 "
  of "pl", "pm": "🐪 "
  of "sql": "🗃 "
  of "vim": "📗 "
  of "el", "lisp", "scm": "λ "
  else: "📄 "

proc createFilerTextBuffer*(state: FilerState, showIcons: bool): TextBuffer =
  ## Create a TextBuffer from filer entries for rendering via the normal view path.
  ## Each row holds only the entry's name, so a search matches names; the icon
  ## or kind marker goes to `state.marks`, drawn left of the text.
  ## Names are sanitized, as a line break in one would take a second row.
  ## Sets custom highlight ColorSegments for entry-type coloring.
  var content = ""
  var lines: seq[string]

  state.markWidth = if showIcons: 4 else: 3
  state.marks = @[]
  for i, entry in state.entries:
    let icon =
      if showIcons:
        pathToIcon(entry)
      else:
        case entry.kind
        of fekDirectory: "▸ "
        of fekSymlink: "@ "
        of fekFile: "  "
    state.marks.add alignLeftDisplay(" " & icon, state.markWidth)

    var line = sanitizeForDisplay(entry.name)
    if entry.isDirectory:
      line.add '/'

    lines.add(line)
    if i > 0:
      content.add('\n')
    content.add(line)

  result = newListingBuffer(content)
  for entry in state.entries:
    result.rowKeys.add entry.name
  if state.entries.len == 0:
    result.rowKeys.add ""
  result.isUtilityBuffer = true
  result.highlightNeedsUpdate = false
  result.language = langNone
  result.takeName(state.currentPath)

  # Build custom highlight ColorSegments for entry-type coloring. Only fixed
  # modifiers are stored; the rest follows the theme through the color index.
  var segments: seq[ColorSegment] = @[]

  for i, entry in state.entries:
    let row = i
    let lastColumn = max(0, lines[row].charLen - 1)
    let (colorIdx, style) =
      if entry.kind == fekDirectory:
        (EditorColorPairIndex.filerDirectory, Style(modifiers: {StyleModifier.Bold}))
      elif entry.kind == fekSymlink:
        if entry.targetKind == fekDirectory:
          (EditorColorPairIndex.filerSymlinkDir, Style(modifiers: {StyleModifier.Bold}))
        else:
          (EditorColorPairIndex.filerSymlink, Style())
      elif entry.isHidden:
        (EditorColorPairIndex.filerHiddenFile, Style())
      elif entry.isExecutable:
        (EditorColorPairIndex.filerExecutable, Style(modifiers: {StyleModifier.Bold}))
      else:
        (EditorColorPairIndex.file, Style())

    segments.add(
      ColorSegment(
        firstRow: row,
        firstColumn: 0,
        lastRow: row,
        lastColumn: lastColumn,
        color: colorIdx,
        style: style,
      )
    )

  result.highlight = Highlight(
    colorSegments: segments, cursorLineColor: some(EditorColorPairIndex.currentFile)
  )
