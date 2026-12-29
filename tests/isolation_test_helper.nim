## Keep tests away from the user's own files, repositories and settings.
## Call these at the top of a test file, before anything reads what they change.

import std/[exitprocs, os, strutils, tempfiles]

proc isolateUserDirs*() =
  ## Point the cache and state directories at a private one, removed at exit,
  ## so an editor under test neither reads nor writes the user's history and
  ## positions.
  # A killed test never gets to its exit, so the parallel runner names a
  # directory it removes itself. Empty means the temp directory.
  let dir = createTempDir("moe_test_cache_", "", getEnv("MOE_TEST_CACHE_ROOT"))
  when defined(windows):
    putEnv("LOCALAPPDATA", dir)
  else:
    putEnv("XDG_CACHE_HOME", dir)
    putEnv("XDG_STATE_HOME", dir)
  addExitProc(
    proc() =
      try:
        removeDir(dir)
      except OSError as e:
        # A process the test left behind may still be writing there.
        stderr.writeLine "Could not remove ", dir, ": ", e.msg
  )

proc isolateGit*() =
  ## Make git use only the directory it is run in, with default settings.
  ## A hook exports `GIT_DIR`, which would send commits to the user's repository.
  var names: seq[string]
  for name, _ in envPairs():
    if name.startsWith("GIT_"):
      names.add name
  for name in names:
    delEnv(name)
  putEnv("GIT_CONFIG_GLOBAL", "/dev/null")
  putEnv("GIT_CONFIG_NOSYSTEM", "1")
  putEnv("GIT_ATTR_NOSYSTEM", "1")
  # The temp directory may itself be inside a repository.
  putEnv("GIT_CEILING_DIRECTORIES", getTempDir())
  # Git looks for the user's ignore and attributes files under this one.
  putEnv("XDG_CONFIG_HOME", "/dev/null")
