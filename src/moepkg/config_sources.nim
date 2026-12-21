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

## The files the config in use was read from, and how to tell that one changed.
##
## Loading reads every config file through a `SourceReader`, which stamps the
## very bytes it hands out. The watcher only stats those files again: it never
## decides on its own which files the config is read from. Loading never puts
## what it read in use: the caller adopts the result or drops it.

import std/[hashes, options, os, tables, times]

import config_dir
from types/config_types import ThemeConfig

when defined(posix):
  import std/posix

type
  ConfigFileRole* = enum
    cfrConfig ## moerc.toml
    cfrKeyMapping ## keybindings.toml
    cfrTheme ## The `kind = "config"` theme in use
    cfrGrammar ## A Matter grammar

  FileState* = enum
    fsMissing ## Not there, or not a regular file (a FIFO, a device)
    fsUnreadable ## There but cannot be read, such as for its permissions
    fsEmpty
    fsContent

  FileStamp* = object
    state*: FileState
    id*: tuple[device: DeviceId, file: FileId]
      ## Tells a symlink pointed at another file with the same time and size.
    modTime*: times.Time
    size*: BiggestInt
    digest*: Hash ## Of the bytes read or written, which alone tell a change.
    racy*: bool
      ## Written too recently to trust its timestamp: another edit can land in
      ## the same tick, so the next check hashes it again.

  SourceFile* = object
    path*: string
    role*: ConfigFileRole
    stamp*: FileStamp
    pending*: bool
      ## Went missing or empty at the last check, which is not a change yet:
      ## an editor that deletes or truncates before writing leaves it so for a
      ## moment.

  InUseFile* = object
    path*: string ## "" for none.
    content*: Option[string]
      ## What the config in use was built from; none when it failed to load
      ## with nothing to keep.

  SavedSettings* = object
    ## The settings in use as moerc.toml last gave or took them: what differs
    ## now was changed in moe.
    settings*: string
      ## As moe writes them. Loading the file again later could give others: a
      ## dir it names may be there or not.
    content*: Option[string]
      ## The file these are all the settings of, "" for none; none when it holds
      ## others too, kept from outside.

  ConfigSources* = object
    ## What the config in use was built from: the result of the last load
    ## put in use, with only one role replaced since by moe's own writes,
    ## `:theme` and the Config view.
    files*: seq[SourceFile] ## As read.
    config*: InUseFile
      ## The moerc.toml in use, which a failure, an emptied or a missing one
      ## keeps; its dir is where saves go and relative paths are taken from.
    savedSettings*: Option[SavedSettings]
      ## None when unknown, as for an editor given its config, which a save
      ## writes whole.
    emptied*: Option[string]
      ## What moerc.toml held with changes from outside when a failed save had to
      ## empty it: the next save takes the empty file as still holding it.
    keyMapping*: InUseFile ## The keybindings.toml in use.
    grammars*: Table[string, string] ## The content of each grammar in use.
    theme*: InUseFile
      ## The `kind = "config"` theme file the colors in use were read from;
      ## the path is "" for the other kinds.
    themeSetting*: Option[ThemeConfig]
      ## The [Theme] setting the colors in use were loaded for, `:theme` and
      ## the Config view included; none before any.
    resolvedTheme*: Option[ThemeConfig]
      ## The theme `themeSetting` stands for: itself, or for one not named the
      ## default as found when the setting took effect.
    configTheme*: ThemeConfig
      ## [Theme] as the config in use took it from moerc.toml, at the last
      ## load or save: a `:theme` pick stays until moerc.toml's changes. The
      ## path is "" when moerc.toml names none.
    fromLoad*: bool
      ## Made by a load, which looks for every config file; not so for an
      ## editor given its config until it starts watching.

proc exists*(stamp: FileStamp): bool =
  stamp.state != fsMissing

proc configDir*(sources: ConfigSources): string =
  ## The dir of the moerc.toml in use. With none in use, the dir of the one
  ## the search finds now, or else the first searched, where one is created.
  if sources.config.path.len > 0:
    return sources.config.path.parentDir
  let found = findConfigFile(ConfigFileName)
  if found.len > 0:
    found.parentDir
  else:
    moeConfigDirs()[0]

proc configFilePath*(sources: ConfigSources): string =
  ## The moerc.toml in use, or where one would be created.
  sources.configDir / ConfigFileName

proc find*(sources: ConfigSources, path: string): int =
  for i, file in sources.files:
    if file.path == path:
      return i
  -1

proc isRegularFile(path: string): bool =
  ## `getFileInfo` calls a FIFO or a device a file too, and reading one may
  ## never end.
  when defined(posix):
    var st: Stat
    stat(path.cstring, st) == 0 and S_ISREG(st.st_mode)
  else:
    true

const RacyWindow = initDuration(seconds = 2)
  ## Covers the coarsest timestamps in use, such as FAT's.

proc statFile*(path: string): FileStamp =
  ## Everything but the digest. Follows symlinks, so a dotfiles link is seen
  ## through.
  try:
    let info = getFileInfo(path)
    if info.kind == pcFile and path.isRegularFile:
      result.state = if info.size == 0: fsEmpty else: fsContent
      result.id = info.id
      result.modTime = info.lastWriteTime
      result.size = info.size
      # A time ahead of the clock (skew, an archive) moves on the next write.
      let age = getTime() - info.lastWriteTime
      result.racy = age < RacyWindow and age > -RacyWindow
  except OSError:
    discard

proc readStamped*(path: string): tuple[stamp: FileStamp, content: Option[string]] =
  ## Stat before reading: an edit landing in between moves the time, so the
  ## next check reads the file again and finds what was read.
  result.stamp = statFile(path)
  if not result.stamp.exists:
    return
  try:
    let content = readFile(path)
    result.stamp.state = if content.len == 0: fsEmpty else: fsContent
    # Of the bytes read, as the digest is, not of those the stat saw.
    result.stamp.size = content.len.BiggestInt
    result.stamp.digest = hash(content)
    result.content = some(content)
  except IOError, OSError:
    result.stamp.state = fsUnreadable

proc sameFile(a, b: FileStamp): bool =
  ## Saving a file unchanged or touching it is not a change.
  a.state == b.state and a.size == b.size and a.digest == b.digest

proc restamp(prior: FileStamp, path: string): FileStamp =
  ## `path` stamped again, read only if its identity, time or size moved.
  ## An unreadable one is always tried again: a chmod moves no time.
  result = statFile(path)
  if not result.exists:
    return
  if prior.state in {fsEmpty, fsContent} and not prior.racy and prior.id == result.id and
      prior.modTime == result.modTime and prior.size == result.size:
    result.state = prior.state
    result.digest = prior.digest
    return
  result = readStamped(path).stamp

type SourceReader* = object
  ## Reads config files for one load, stamping what it hands out.
  prior*: ConfigSources ## In use: what a failing file falls back to.
  next*: ConfigSources ## In use if this load is adopted.

proc initSourceReader*(prior = ConfigSources()): SourceReader =
  SourceReader(prior: prior)

proc record(r: var SourceReader, file: SourceFile) =
  let i = r.next.find(file.path)
  if i >= 0:
    r.next.files[i] = file
  else:
    r.next.files.add file

proc read*(
    r: var SourceReader, path: string, role: ConfigFileRole
): tuple[state: FileState, content: Option[string]] =
  ## `path` as on disk; the content is none unless it could be read.
  let (stamp, content) = readStamped(path)
  r.record SourceFile(path: path, role: role, stamp: stamp)
  (stamp.state, content)

proc searchSource*(
    r: var SourceReader, name: string, role: ConfigFileRole
): tuple[path: string, state: FileState, content: Option[string]] =
  ## The first of `configFileCandidates(name)` that is there, readable or
  ## not, and what was read from it; the path is "" when none is. Each
  ## candidate up to it is recorded, so that one created earlier in the search
  ## order is a change.
  for path in configFileCandidates(name):
    let (state, content) = r.read(path, role)
    if state != fsMissing:
      return (path, state, content)

proc replaceRole*(
    sources: var ConfigSources, role: ConfigFileRole, fresh: ConfigSources
) =
  ## The files and the content in use for `role` replaced with those in
  ## `fresh`, as after reading only them again.
  var files: seq[SourceFile]
  for file in sources.files:
    if file.role != role:
      files.add file
  for file in fresh.files:
    if file.role == role:
      files.add file
  sources.files = files
  case role
  of cfrConfig:
    sources.config = fresh.config
  of cfrKeyMapping:
    sources.keyMapping = fresh.keyMapping
  of cfrTheme:
    sources.theme = fresh.theme
    sources.themeSetting = fresh.themeSetting
    sources.resolvedTheme = fresh.resolvedTheme
  of cfrGrammar:
    sources.grammars = fresh.grammars

proc recordWrite*(
    sources: var ConfigSources, path: string, role: ConfigFileRole, content: string
) =
  ## moe itself wrote `content` to `path`: not a change. Racy, so an outside
  ## edit landing between the write and the stat is still read next time. A
  ## moerc.toml written is the one in use; a theme file only counts when it is
  ## the one in use.
  if role == cfrTheme and path != sources.theme.path:
    return
  var file = SourceFile(path: path, role: role, stamp: statFile(path))
  if file.stamp.exists:
    file.stamp.state = if content.len == 0: fsEmpty else: fsContent
    file.stamp.digest = hash(content)
    file.stamp.racy = true
  let i = sources.find(path)
  if i >= 0:
    sources.files[i] = file
  else:
    sources.files.add file
  case role
  of cfrConfig:
    sources.config = InUseFile(path: path, content: some(content))
  of cfrTheme:
    sources.theme = InUseFile(path: path, content: some(content))
  else:
    discard

proc goneNow(before: SourceFile, now: FileStamp): bool =
  ## Whether a file with content before is missing or empty now, or one
  ## missing before is there but empty. That is not a change at first sight:
  ## an editor that deletes, truncates or creates before writing leaves it so
  ## for a moment.
  case before.stamp.state
  of fsContent:
    now.state in {fsMissing, fsEmpty}
  of fsMissing:
    now.state == fsEmpty
  else:
    false

proc check(file: var SourceFile): bool =
  ## Whether `file` changed since it was read; only what tells the same
  ## content is brought up to date. One gone missing or empty is pending at
  ## first, and a change once it stays so for the next check too.
  let now = restamp(file.stamp, file.path)
  if file.goneNow(now):
    if file.pending:
      return true
    file.pending = true
    return false
  file.pending = false
  if not sameFile(file.stamp, now):
    return true
  file.stamp = now

proc checkSources*(sources: var ConfigSources): seq[string] =
  ## The files that changed since `sources` was read, to read the config
  ## again; empty when there is nothing to read. Nothing is read while a file
  ## has just gone missing or empty: loading now would see it mid-rewrite, so
  ## the changes wait for the next check. The stamps of changed files stay as
  ## read: the load that follows records what it reads.
  var files = sources.files
  var newlyPending = false
  for file in files.mitems:
    let wasPending = file.pending
    if file.check:
      result.add file.path
    newlyPending = newlyPending or (file.pending and not wasPending)
  if newlyPending:
    # One confirmed gone this time stays pending, so it is confirmed again
    # with the rest.
    for i, file in files:
      sources.files[i].pending = file.pending
    return @[]
  sources.files = files

proc deferGone*(inUse: var ConfigSources, loaded: ConfigSources): bool =
  ## Whether `loaded` saw a file go missing or empty that no check has seen so
  ## yet, as when an editor rewrites it between the check and the load. Such
  ## a load is dropped and the file pending, as a check would have it.
  for file in loaded.files:
    let i = inUse.find(file.path)
    if i >= 0 and not inUse.files[i].pending and inUse.files[i].goneNow(file.stamp):
      inUse.files[i].pending = true
      result = true

proc changedRoles*(inUse, loaded: ConfigSources): set[ConfigFileRole] =
  ## The roles of the files whose content differs between `inUse` and
  ## `loaded`, or that only one of them read.
  for file in loaded.files:
    let i = inUse.find(file.path)
    if i < 0 or not sameFile(inUse.files[i].stamp, file.stamp):
      result.incl file.role
  for file in inUse.files:
    if loaded.find(file.path) < 0:
      result.incl file.role
