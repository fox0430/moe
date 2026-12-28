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

## Command line argument parsing
##
## This module handles parsing of command line arguments and provides
## configuration for the editor startup.

import std/[options, os, strutils, terminal]

import app_info, config, startup_command

export startup_command

type CmdLineConfig* = object ## Command line configuration
  debugEnabled*: bool ## Enable debug logging
  clearLog*: bool ## Clear existing log file on start, with debugEnabled
  isReadonly*: bool ## Open files in readonly mode
  filePaths*: seq[string] ## File paths to open (supports multiple files)
  pipedTextFirst*: bool
    ## `-` came before any file: the text piped in is shown, not the first file.
  startupCommands*: seq[StartupCommand] ## In the order typed.
  bufferBackend*: Option[BufferBackendKind]
    ## Override of the configured buffer backend. `none` keeps the TOML value.

proc showVersion() =
  ## Display version info and exit
  echo generateVersionInfoMessage()
  quit(0)

proc showHelp() =
  ## Display help message and exit
  const HelpMessage = """
Usage:
  moe [arguments] [file ..]  Edit files
  command | moe [-]          Edit text from stdin

Arguments:
  -                        Show the text from stdin, not the first file
  +N                       Start at line N
  +                        Start at the last line
  +/pat                    Start at the next line matching pat
  +{command}               Run an Ex command on the first file
  --                       Only file names after this
  -R                       Readonly mode
  -d, --debug              Enable debug logging
  --clear-log              With --debug, clear the existing log file on start
  --buffer-backend=<name>  Override buffer backend for this session
                           (auto, gapBuffer, sqrtDecomp, rope, pieceTable)
  -h, --help               Print this help
  -v, --version            Print version
"""

  echo generateVersionInfoMessage() & "\n\n" & HelpMessage
  quit(0)

proc showUnknownArgsError(arg: string) =
  stderr.styledWriteLine(
    ForegroundColor.fgRed, "Error: Unknown argument: \"" & arg & "\""
  )
  echo """Please check "moe -h""""
  quit(1)

proc parseBufferBackendArg(value: string): BufferBackendKind =
  case value
  of "auto":
    bbcAuto
  of "gapBuffer":
    bbcGapBuffer
  of "sqrtDecomp":
    bbcSqrtDecomp
  of "rope":
    bbcRope
  of "pieceTable":
    bbcPieceTable
  else:
    stderr.styledWriteLine(
      ForegroundColor.fgRed,
      "Error: Invalid value for --buffer-backend: \"" & value & "\"",
    )
    stderr.writeLine "Valid values: auto, gapBuffer, sqrtDecomp, rope, pieceTable"
    quit(1)

const StdinPaths = ["/dev/stdin", "/dev/fd/0", "/proc/self/fd/0"]
  ## By the time files open, the terminal has taken the pipe's place there.

proc parseCmdLine*(args: seq[string] = commandLineParams()): CmdLineConfig =
  ## Parse command line arguments and return configuration
  result = CmdLineConfig(bufferBackend: none(BufferBackendKind))

  var onlyFiles = false
  for arg in args:
    if arg in StdinPaths:
      # As `-`, after `--` too.
      if result.filePaths.len == 0:
        result.pipedTextFirst = true
      continue
    if onlyFiles:
      result.filePaths.add(arg)
      continue
    case arg
    of "--":
      onlyFiles = true
    of "-":
      # Piped text is read with or without it; it only says what comes first.
      if result.filePaths.len == 0:
        result.pipedTextFirst = true
    of "-v", "--version":
      showVersion()
    of "-h", "--help":
      showHelp()
    of "-d", "--debug":
      result.debugEnabled = true
    of "--clear-log":
      result.clearLog = true
    of "-R":
      result.isReadonly = true
    else:
      if arg.startsWith("--buffer-backend="):
        let value = arg["--buffer-backend=".len .. ^1]
        result.bufferBackend = some(parseBufferBackendArg(value))
      elif arg.startsWith("+"):
        let command = parseStartupCommand(arg)
        if command.isSome:
          result.startupCommands.add(command.get)
        else:
          showUnknownArgsError(arg)
      elif not arg.startsWith("-"):
        result.filePaths.add(arg)
      else:
        showUnknownArgsError(arg)
