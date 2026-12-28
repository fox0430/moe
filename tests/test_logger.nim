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

import std/[unittest, os, strutils, importutils, posix]

import ../src/moepkg/logger {.all.}

privateAccess(Logger)

suite "logger - LogLevel":
  test "logLevelToStr Debug":
    check logLevelToStr(LogLevel.Debug) == "DEBUG"

  test "logLevelToStr Info":
    check logLevelToStr(LogLevel.Info) == "INFO"

  test "logLevelToStr Warn":
    check logLevelToStr(LogLevel.Warn) == "WARN"

  test "logLevelToStr Error":
    check logLevelToStr(LogLevel.Error) == "ERROR"

suite "logger - Initialization":
  test "initLogger default creates disabled logger":
    let logger = initLogger()
    check not logger.enabled

  test "initLogger with enabled=true":
    let logger = initLogger(enabled = true)
    if logger.enabled:
      logger.close()

  test "initLogger with custom log level":
    let logger = initLogger(minLevel = LogLevel.Warn)
    check logger.minLevel == LogLevel.Warn

suite "logger - clearOnStart":
  setup:
    let
      oldDir = getCurrentDir()
      dir = getTempDir() / "moe_test_logger_clear_on_start_" & $getCurrentProcessId()
      logPath = dir / "moe-debug.log"
    createDir(dir)
    setCurrentDir(dir)
    writeFile(logPath, "old\n")

  teardown:
    setCurrentDir(oldDir)
    removeDir(dir)

  test "An enabled logger clears the log of an earlier run":
    let logger = initLogger(enabled = true, clearOnStart = true)
    logger.log(LogLevel.Info, "test", "new")
    logger.close()
    let text = readFile(logPath)
    check "old" notin text
    check "new" in text

  test "An enabled logger keeps the earlier log without clearOnStart":
    let logger = initLogger(enabled = true)
    logger.log(LogLevel.Info, "test", "new")
    logger.close()
    let text = readFile(logPath)
    check "old" in text
    check "new" in text

  test "A disabled logger leaves the log alone":
    let logger = initLogger(enabled = false, clearOnStart = true)
    check not logger.enabled
    check readFile(logPath) == "old\n"

  test "An enabled logger falls back when the earlier log is read-only":
    if geteuid() == 0:
      skip() # root can write to read-only files
    else:
      let
        fallbackDir = dir / "tmp"
        hadTmpDir = existsEnv("TMPDIR")
        oldTmpDir = getEnv("TMPDIR")
      createDir(fallbackDir)
      putEnv("TMPDIR", fallbackDir)
      defer:
        if hadTmpDir:
          putEnv("TMPDIR", oldTmpDir)
        else:
          delEnv("TMPDIR")
      setFilePermissions(logPath, {fpUserRead})

      let logger = initLogger(enabled = true, clearOnStart = true)
      check logger.enabled
      logger.log(LogLevel.Info, "test", "new")
      logger.close()
      check logger.filePath == fallbackDir / "moe-debug.log"
      check "new" in readFile(fallbackDir / "moe-debug.log")
      check readFile(logPath) == "old\n"

suite "logger - Log level filtering":
  test "log does nothing when logger is disabled":
    let logger = initLogger(enabled = false)
    logger.log(LogLevel.Debug, "test", "message")
    logger.log(LogLevel.Error, "test", "message")

  test "log does nothing with nil logger":
    var logger: Logger = nil
    logger.log(LogLevel.Debug, "test", "message")

suite "logger - File writing":
  test "logger writes to file":
    let logger = initLogger(enabled = true)
    if logger.enabled:
      logger.log(LogLevel.Info, "test_module", "test message")
      logger.close()

      let logPath = logger.filePath
      if fileExists(logPath):
        let content = readFile(logPath)
        check "INFO" in content
        check "test_module" in content
        check "test message" in content

suite "logger - Global logger":
  test "getGlobalLogger returns non-nil":
    let logger = getGlobalLogger()
    check not logger.isNil

  test "setGlobalLogger and getGlobalLogger round trip":
    let original = getGlobalLogger()
    let newLogger = initLogger(minLevel = LogLevel.Error)
    setGlobalLogger(newLogger)
    check getGlobalLogger() == newLogger
    setGlobalLogger(original)

suite "logger - isEnabled":
  test "nil logger is not enabled":
    var logger: Logger = nil
    check not logger.isEnabled

  test "disabled logger is not enabled":
    let logger = initLogger(enabled = false)
    check not logger.isEnabled

  test "enabled logger reports enabled":
    let logger = initLogger(enabled = true)
    # Only assert when the file actually opened; on a read-only CWD the logger
    # disables itself, which isEnabled must then report faithfully.
    check logger.isEnabled == logger.enabled
    if logger.enabled:
      logger.close()

suite "logger - Convenience procs":
  test "logDebug does not crash":
    logDebug("test", "debug message")

  test "logInfo does not crash":
    logInfo("test", "info message")

  test "logWarn does not crash":
    logWarn("test", "warn message")

  test "logError does not crash":
    logError("test", "error message")
