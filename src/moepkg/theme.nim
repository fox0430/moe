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

## Default theme definitions for moe editor
##
## This module puts the default theme in use, and holds the built-in dark and
## light colors that a theme leaving some out takes them from.

import std/[os, strutils]

import color, config_dir, theme_one_dark

export theme_one_dark

const
  DefaultThemeName* = "default" ## The `:theme` name of the built-in colors
  ThemeFileExt* = ".toml"

proc userThemesDirs*(): seq[string] =
  ## Where `:theme` looks for theme files, the first match winning.
  for base in moeConfigDirs():
    result.add base / "themes"

proc findUserTheme*(name: string): string =
  ## The theme file `:theme` loads for `name`, or "" if there is none. A name
  ## is a file in a themes directory, never a path out of it.
  if name.len == 0 or name.contains({DirSep, AltSep}):
    return ""
  for dir in userThemesDirs():
    let path = dir / (name & ThemeFileExt)
    if fileExists(path):
      return path

proc makeColorPair(fg, bg: string): ColorPair =
  ## Helper to create a ColorPair from two hex color strings
  ColorPair(foreground: ThemeColor(rgb: rgb(fg)), background: ThemeColor(rgb: rgb(bg)))

proc makeColorPairDefaultBg(fg: string): ColorPair =
  ## Helper to create a ColorPair with default background (#000000)
  makeColorPair(fg, "#000000")

proc makeColorPairTermDefaultFg(bg: string): ColorPair =
  ## Helper to create a ColorPair with terminal-default foreground and a fixed
  ## background. Used for highlight tints that keep the underlying text's
  ## terminal-default foreground (e.g. LSP document highlight).
  ColorPair(
    foreground: ThemeColor(rgb: TerminalDefaultRgb),
    background: ThemeColor(rgb: rgb(bg)),
  )

const PickerColorFallbacks* = [
  # Each picker entry and the entry it takes a color from when a theme leaves
  # it out, as telescope's highlight groups link to NormalFloat and such.
  # An entry may name one listed before it.
  (EditorColorPairIndex.picker, EditorColorPairIndex.popupWindow),
  (EditorColorPairIndex.pickerBorder, EditorColorPairIndex.popupWindowBorder),
  (EditorColorPairIndex.pickerTitle, EditorColorPairIndex.pickerBorder),
  (EditorColorPairIndex.pickerSelection, EditorColorPairIndex.popupWinCurrentLine),
  (EditorColorPairIndex.pickerMatch, EditorColorPairIndex.popupWindowMatch),
  (EditorColorPairIndex.pickerMatchSel, EditorColorPairIndex.popupWindowMatchSel),
  (EditorColorPairIndex.pickerDetail, EditorColorPairIndex.popupWindowDetail),
  # The preview's bg sits under its syntax colors, as telescope's previewer
  # links TelescopePreviewNormal to TelescopeNormal.
  (EditorColorPairIndex.pickerPreview, EditorColorPairIndex.picker),
  # The hit's line, as telescope's TelescopePreviewLine links to Visual.
  (EditorColorPairIndex.pickerPreviewLine, EditorColorPairIndex.selectArea),
  # A grep's match, as telescope's TelescopePreviewMatch links to Search.
  (EditorColorPairIndex.pickerPreviewMatch, EditorColorPairIndex.searchResult),
]

proc withPickerLinks*(colors: ThemeColors): ThemeColors =
  ## `colors` with each picker entry set from the entry it falls back to.
  result = colors
  for (picker, generic) in PickerColorFallbacks:
    result[picker] = result[generic]

proc withPreviewBg(colors: ThemeColors, bg: string): ThemeColors =
  ## `colors` with the picker preview on `bg`, for a popup whose bg would hide
  ## the syntax colors drawn on it.
  result = colors
  result[EditorColorPairIndex.pickerPreview].background = ThemeColor(rgb: rgb(bg))

const DefaultColors*: ThemeColors = withPickerLinks(
  # What a theme file or a VS Code theme starts from; the default theme itself
  # is `OneDarkColors`.
  [
    # Basic
    EditorColorPairIndex.default: makeColorPair("#dadada", "#000000"),
    EditorColorPairIndex.lineNum: makeColorPair("#636d83", "#000000"),
    EditorColorPairIndex.currentLineNum: makeColorPair("#56b6c2", "#000000"),
    EditorColorPairIndex.sidebarSessionModifiedSign: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.sidebarSessionInsertedSign: makeColorPair("#98c379", "#000000"),

    # Status line - Normal mode
    EditorColorPairIndex.statusLineNormalMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineNormalModeLabel: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineNormalModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Insert mode
    EditorColorPairIndex.statusLineInsertMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineInsertModeLabel: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineInsertModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Visual mode
    EditorColorPairIndex.statusLineVisualMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineVisualModeLabel: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineVisualModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Replace mode
    EditorColorPairIndex.statusLineReplaceMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineReplaceModeLabel: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineReplaceModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Filer mode
    EditorColorPairIndex.statusLineFilerMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineFilerModeLabel: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineFilerModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Command mode
    EditorColorPairIndex.statusLineExMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineExModeLabel: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineExModeInactive: makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Log viewer mode
    EditorColorPairIndex.statusLineLogViewerMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineLogViewerModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineLogViewerModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Help mode
    EditorColorPairIndex.statusLineHelpMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineHelpModeLabel: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineHelpModeInactive: makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Buffer manager mode
    EditorColorPairIndex.statusLineBufferManagerMode:
      makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineBufferManagerModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineBufferManagerModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Bookmark manager mode
    EditorColorPairIndex.statusLineBookmarkManagerMode:
      makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineBookmarkManagerModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineBookmarkManagerModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Backup manager mode
    EditorColorPairIndex.statusLineBackupManagerMode:
      makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineBackupManagerModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineBackupManagerModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Recovery manager mode
    EditorColorPairIndex.statusLineRecoveryManagerMode:
      makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineRecoveryManagerModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineRecoveryManagerModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Diff viewer mode
    EditorColorPairIndex.statusLineDiffViewerMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineDiffViewerModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineDiffViewerModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Recent file mode
    EditorColorPairIndex.statusLineRecentFileMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineRecentFileModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineRecentFileModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Debug mode
    EditorColorPairIndex.statusLineDebugMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineDebugModeLabel: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineDebugModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Configuration mode
    EditorColorPairIndex.statusLineConfigMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineConfigModeLabel: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineConfigModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - References mode
    EditorColorPairIndex.statusLineReferencesMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineReferencesModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineReferencesModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Document symbol mode
    EditorColorPairIndex.statusLineDocumentSymbolMode:
      makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineDocumentSymbolModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineDocumentSymbolModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Call hierarchy mode
    EditorColorPairIndex.statusLineCallHierarchyMode:
      makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineCallHierarchyModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineCallHierarchyModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Terminal mode
    EditorColorPairIndex.statusLineTerminalMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineTerminalModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineTerminalModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - File tree mode
    EditorColorPairIndex.statusLineFileTreeMode: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.statusLineFileTreeModeLabel:
      makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.statusLineFileTreeModeInactive:
      makeColorPair("#c0c5d0", "#3e4480"),

    # Status line - Git info
    EditorColorPairIndex.statusLineGitChangedLines: makeColorPair("#ffffff", "#3d59a1"),
    EditorColorPairIndex.statusLineGitBranch: makeColorPair("#ffffff", "#3d59a1"),

    # Tab line
    EditorColorPairIndex.tab: makeColorPair("#949494", "#262626"),
    EditorColorPairIndex.currentTab: makeColorPair("#ffffff", "#1e1e1e"),

    # Command line
    EditorColorPairIndex.commandLine: makeColorPair("#ffffff", "#000000"),

    # Messages
    EditorColorPairIndex.errorMessage: makeColorPair("#e06c75", "#000000"),
    EditorColorPairIndex.warnMessage: makeColorPair("#e5c07b", "#000000"),

    # Search result
    EditorColorPairIndex.searchResult: makeColorPair("#ffffff", "#be5046"),
    EditorColorPairIndex.findCharMatch: makeColorPair("#ffffff", "#be5046"),

    # Visual mode selection
    EditorColorPairIndex.selectArea: makeColorPair("#ffffff", "#5c3d6e"),

    # Syntax highlighting - Core
    EditorColorPairIndex.keyword: makeColorPairDefaultBg("#5fd7ff"),
    EditorColorPairIndex.functionName: makeColorPairDefaultBg("#61afef"),
    EditorColorPairIndex.typeName: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.boolean: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.specialVar: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.builtin: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.charLit: makeColorPairDefaultBg("#98c379"),
    EditorColorPairIndex.stringLit: makeColorPairDefaultBg("#98c379"),
    EditorColorPairIndex.binNumber: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.decNumber: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.floatNumber: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.hexNumber: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.octNumber: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.comment: makeColorPairDefaultBg("#5c6773"),
    EditorColorPairIndex.longComment: makeColorPairDefaultBg("#5c6773"),
    EditorColorPairIndex.docComment: makeColorPairDefaultBg("#7a8a99"),
    EditorColorPairIndex.docLongComment: makeColorPairDefaultBg("#7a8a99"),
    EditorColorPairIndex.whitespace: makeColorPairDefaultBg("#4b5263"),
    EditorColorPairIndex.preprocessor: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.pragma: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.identifier: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.table: makeColorPairDefaultBg("#0087af"),
    EditorColorPairIndex.date: makeColorPairDefaultBg("#0087af"),
    EditorColorPairIndex.logError: makeColorPairDefaultBg("#e06c75"),
    EditorColorPairIndex.logWarning: makeColorPairDefaultBg("#e5c07b"),
    EditorColorPairIndex.logInfo: makeColorPairDefaultBg("#61afef"),
    EditorColorPairIndex.logUuid: makeColorPairDefaultBg("#56b6c2"),
    EditorColorPairIndex.operator: makeColorPairDefaultBg("#89ddff"),
    EditorColorPairIndex.property: makeColorPairDefaultBg("#61afef"),

    # Syntax highlighting - Markdown
    EditorColorPairIndex.markdownCodeBlock: makeColorPair("#dadada", "#1a1a2e"),
    EditorColorPairIndex.markdownHeading: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.markdownCode: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.markdownLinkUrl: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.markdownListMarker: makeColorPairDefaultBg("#89ddff"),
    EditorColorPairIndex.markdownFrontmatter: makeColorPairDefaultBg("#c678dd"),

    # Syntax highlighting - Extended (LSP semantic tokens)
    EditorColorPairIndex.namespace: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.className: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.enumName: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.enumMember: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.interfaceName: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.typeParameter: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.parameter: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.variable: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.lspString: makeColorPairDefaultBg("#98c379"),
    EditorColorPairIndex.event: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.function: makeColorPairDefaultBg("#61afef"),
    EditorColorPairIndex.`method`: makeColorPairDefaultBg("#61afef"),
    EditorColorPairIndex.`macro`: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.regexp: makeColorPairDefaultBg("#98c379"),
    EditorColorPairIndex.decorator: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.angle: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.arithmetic: makeColorPairDefaultBg("#89ddff"),
    EditorColorPairIndex.attribute: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.attributeBracket: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.bitwise: makeColorPairDefaultBg("#89ddff"),
    EditorColorPairIndex.brace: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.bracket: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.builtinAttribute: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.builtinType: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.colon: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.comma: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.comparison: makeColorPairDefaultBg("#89ddff"),
    EditorColorPairIndex.constParameter: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.derive: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.deriveHelper: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.dot: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.escapeSequence: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.invalidEscapeSequence: makeColorPairDefaultBg("#e06c75"),
    EditorColorPairIndex.formatSpecifier: makeColorPairDefaultBg("#d19a66"),
    EditorColorPairIndex.generic: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.label: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.lifetime: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.logical: makeColorPairDefaultBg("#89ddff"),
    EditorColorPairIndex.macroBang: makeColorPairDefaultBg("#c678dd"),
    EditorColorPairIndex.parenthesis: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.punctuation: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.selfKeyword: makeColorPairDefaultBg("#e06c75"),
    EditorColorPairIndex.selfTypeKeyword: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.semicolon: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.typeAlias: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.toolModule: makeColorPairDefaultBg("#dadada"),
    EditorColorPairIndex.union: makeColorPairDefaultBg("#2ac3de"),
    EditorColorPairIndex.unresolvedReference: makeColorPairDefaultBg("#dadada"),

    # LSP features
    EditorColorPairIndex.inlayHint: makeColorPairDefaultBg("#636d83"),
    EditorColorPairIndex.codeLens: makeColorPairDefaultBg("#636d83"),

    # Filer mode
    EditorColorPairIndex.currentFile: makeColorPair("#000000", "#61afef"),
    EditorColorPairIndex.file: makeColorPairDefaultBg("#dadada"),

    # Popup window
    EditorColorPairIndex.popupWindow: makeColorPair("#ffffff", "#000000"),
    EditorColorPairIndex.popupWinCurrentLine: makeColorPair("#ffffff", "#3e4452"),
    EditorColorPairIndex.popupWindowBorder: makeColorPair("#636d83", "#000000"),
    EditorColorPairIndex.popupWindowDetail: makeColorPair("#636d83", "#000000"),
    EditorColorPairIndex.popupWindowScrollBar: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.popupWindowActiveParameter: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.popupWindowMatch: makeColorPair("#61afef", "#000000"),
    EditorColorPairIndex.popupWindowMatchSel: makeColorPair("#61afef", "#3e4452"),

    # Picker: each set from the entry it falls back to, by withPickerLinks
    EditorColorPairIndex.picker: ColorPair(),
    EditorColorPairIndex.pickerBorder: ColorPair(),
    EditorColorPairIndex.pickerTitle: ColorPair(),
    EditorColorPairIndex.pickerSelection: ColorPair(),
    EditorColorPairIndex.pickerMatch: ColorPair(),
    EditorColorPairIndex.pickerMatchSel: ColorPair(),
    EditorColorPairIndex.pickerDetail: ColorPair(),
    EditorColorPairIndex.pickerPreview: ColorPair(),
    EditorColorPairIndex.pickerPreviewLine: ColorPair(),
    EditorColorPairIndex.pickerPreviewMatch: ColorPair(),

    # Notification popup
    EditorColorPairIndex.notificationPopupInfo: makeColorPair("#ffffff", "#323232"),
    EditorColorPairIndex.notificationPopupInfoBorder:
      makeColorPair("#808080", "#323232"),
    EditorColorPairIndex.notificationPopupWarning: makeColorPair("#ffffff", "#323232"),
    EditorColorPairIndex.notificationPopupWarningBorder:
      makeColorPair("#ffff00", "#323232"),
    EditorColorPairIndex.notificationPopupError: makeColorPair("#ffffff", "#323232"),
    EditorColorPairIndex.notificationPopupErrorBorder:
      makeColorPair("#ff0000", "#323232"),

    # Highlighting
    EditorColorPairIndex.replaceText: makeColorPair("#ffffff", "#be5046"),
    EditorColorPairIndex.yankHighlight: makeColorPair("#000000", "#e5c07b"),
    EditorColorPairIndex.parenPair: makeColorPair("#ffffff", "#61afef"),
    EditorColorPairIndex.currentWord: makeColorPair("#ffffff", "#808080"),
    EditorColorPairIndex.snippetTabStop: makeColorPair("#ffffff", "#5c3d6e"),
    EditorColorPairIndex.highlightFullWidthSpace: makeColorPair("#dadada", "#ff0000"),
    EditorColorPairIndex.highlightTrailingSpaces: makeColorPair("#dadada", "#ff0000"),
    EditorColorPairIndex.reservedWord: makeColorPair("#ffffff", "#808080"),

    # Syntax checker
    EditorColorPairIndex.syntaxCheckInfo: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.syntaxCheckHint: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.syntaxCheckWarn: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.syntaxCheckErr: makeColorPair("#e06c75", "#000000"),

    # Git
    EditorColorPairIndex.gitConflict: makeColorPair("#ffffff", "#3a1e1e"),
    EditorColorPairIndex.gitConflictMarker: makeColorPair("#ffffff", "#be5046"),
    EditorColorPairIndex.gitConflictOurs: makeColorPair("#ffffff", "#2f2540"),
    EditorColorPairIndex.gitConflictBase: makeColorPair("#dadada", "#3a2f1a"),
    EditorColorPairIndex.gitConflictTheirs: makeColorPair("#ffffff", "#1a2f3a"),

    # Backup manager
    EditorColorPairIndex.backupManagerCurrentLine: makeColorPair("#ffffff", "#008080"),

    # Recovery manager
    EditorColorPairIndex.recoveryManagerCurrentLine: makeColorPair("#ffffff", "#008080"),

    # Diff viewer
    EditorColorPairIndex.diffViewerAddedLine: makeColorPair("#98c379", "#000000"),
    EditorColorPairIndex.diffViewerDeletedLine: makeColorPair("#e06c75", "#000000"),

    # Configuration mode
    EditorColorPairIndex.configModeCurrentLine: makeColorPair("#ffffff", "#008080"),

    # Current line background
    EditorColorPairIndex.currentLineBg: makeColorPair("#dadada", "#3e4452"),
    EditorColorPairIndex.currentColumnBg: makeColorPair("#dadada", "#3e4452"),
    EditorColorPairIndex.foldingLine: makeColorPair("#808080", "#3f3f3f"),

    # Side bar
    EditorColorPairIndex.sidebarGitAddedSign: makeColorPair("#98c379", "#000000"),
    EditorColorPairIndex.sidebarGitDeletedSign: makeColorPair("#e06c75", "#000000"),
    EditorColorPairIndex.sidebarGitChangedSign: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.sidebarGitConflictSign: makeColorPair("#e06c75", "#000000"),
    EditorColorPairIndex.sidebarSyntaxCheckInfoSign: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.sidebarSyntaxCheckHintSign: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.sidebarSyntaxCheckWarnSign: makeColorPair("#e5c07b", "#000000"),
    EditorColorPairIndex.sidebarSyntaxCheckErrSign: makeColorPair("#e06c75", "#000000"),
    EditorColorPairIndex.sidebarBookmarkSign: makeColorPair("#56b6c2", "#000000"),

    # Viewer common colors
    EditorColorPairIndex.viewerHeader: makeColorPair("#d7af00", "#000000"),
    EditorColorPairIndex.viewerSelectedLine: makeColorPair("#000000", "#ffffff"),
    EditorColorPairIndex.viewerEmptyMessage: makeColorPair("#8a8a8a", "#000000"),

    # Filer mode specific
    EditorColorPairIndex.filerDirectory: makeColorPairDefaultBg("#61afef"),
    EditorColorPairIndex.filerSymlink: makeColorPairDefaultBg("#00ffff"),
    EditorColorPairIndex.filerSymlinkDir: makeColorPairDefaultBg("#875fd7"),
    EditorColorPairIndex.filerHiddenFile: makeColorPairDefaultBg("#808080"),
    EditorColorPairIndex.filerExecutable: makeColorPairDefaultBg("#5fff5f"),

    # Buffer manager specific
    EditorColorPairIndex.bufferManagerActive: makeColorPairDefaultBg("#5fff5f"),
    EditorColorPairIndex.bufferManagerModified: makeColorPairDefaultBg("#ff8700"),

    # Configuration mode specific
    EditorColorPairIndex.configModeSection: makeColorPair("#5fff5f", "#000000"),
    EditorColorPairIndex.configModeEditMode: makeColorPair("#000000", "#d7af00"),
    EditorColorPairIndex.configModePopupBg: makeColorPair("#ffffff", "#323232"),
    EditorColorPairIndex.configModePopupSelected: makeColorPair("#ffffff", "#005faf"),

    # Diff viewer specific
    EditorColorPairIndex.diffViewerHeader: makeColorPairDefaultBg("#00afaf"),
    EditorColorPairIndex.diffViewerMeta: makeColorPairDefaultBg("#d7af00"),
    EditorColorPairIndex.diffViewerAddedWord: makeColorPairTermDefaultFg("#2f6b3a"),
    EditorColorPairIndex.diffViewerDeletedWord: makeColorPairTermDefaultFg("#74323a"),
    EditorColorPairIndex.diffViewerAddedLineBg: makeColorPairTermDefaultFg("#17301c"),
    EditorColorPairIndex.diffViewerDeletedLineBg: makeColorPairTermDefaultFg("#331a1d"),
    EditorColorPairIndex.diffViewerFiller: makeColorPair("#585858", "#1c1c1c"),

    # Other viewers
    EditorColorPairIndex.recentFileMissing: makeColorPairDefaultBg("#606060"),
    EditorColorPairIndex.debugViewerSectionHeader: makeColorPairDefaultBg("#87afff"),
    EditorColorPairIndex.referencesViewerHeader: makeColorPairDefaultBg("#0087ff"),
    EditorColorPairIndex.documentSymbolViewerHeader: makeColorPairDefaultBg("#afd700"),
    EditorColorPairIndex.callHierarchyViewerHeader: makeColorPairDefaultBg("#afd700"),
    EditorColorPairIndex.helpViewerSectionHeader: makeColorPairDefaultBg("#5f87ff"),

    # Indentation guide
    EditorColorPairIndex.indentationLine: makeColorPairDefaultBg("#464646"),
    EditorColorPairIndex.invalidByte: makeColorPairDefaultBg("#d75f5f"),

    # Scroll bar
    EditorColorPairIndex.scrollBarThumb: makeColorPair("#787878", "#787878"),
    EditorColorPairIndex.scrollBarTrack: makeColorPairDefaultBg("#323232"),

    # LSP document highlight
    EditorColorPairIndex.documentHighlightText: makeColorPairTermDefaultFg("#3c3c50"),
    EditorColorPairIndex.documentHighlightRead: makeColorPairTermDefaultFg("#284628"),
    EditorColorPairIndex.documentHighlightWrite: makeColorPairTermDefaultFg("#503232"),

    # Temporary message area
    EditorColorPairIndex.tempMessageBorder: makeColorPairTermDefaultFg("#ffffff"),
  ]
)

# The bundled light theme, for theme sources that leave colors unset on a light
# surface. It sets every entry: one it left out would stay dark. A test checks
# it against example/themes/light.toml.
const LightColors*: ThemeColors = withPickerLinks(
    [
      # Basic
      EditorColorPairIndex.default: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.lineNum: makeColorPair("#8a8a8a", "#000000"),
      EditorColorPairIndex.currentLineNum: makeColorPair("#ffffff", "#000000"),
      EditorColorPairIndex.sidebarSessionModifiedSign:
        makeColorPair("#b8860b", "#ffffff"),
      EditorColorPairIndex.sidebarSessionInsertedSign:
        makeColorPair("#008000", "#ffffff"),

      # Status line - Normal mode
      EditorColorPairIndex.statusLineNormalMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineNormalModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineNormalModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Insert mode
      EditorColorPairIndex.statusLineInsertMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineInsertModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineInsertModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Visual mode
      EditorColorPairIndex.statusLineVisualMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineVisualModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineVisualModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Replace mode
      EditorColorPairIndex.statusLineReplaceMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineReplaceModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineReplaceModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Filer mode
      EditorColorPairIndex.statusLineFilerMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineFilerModeLabel: makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineFilerModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Command mode
      EditorColorPairIndex.statusLineExMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineExModeLabel: makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineExModeInactive: makeColorPair("#000000", "#a8a854"),

      # Status line - Log viewer mode
      EditorColorPairIndex.statusLineLogViewerMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineLogViewerModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineLogViewerModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Help mode
      EditorColorPairIndex.statusLineHelpMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineHelpModeLabel: makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineHelpModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Buffer manager mode
      EditorColorPairIndex.statusLineBufferManagerMode:
        makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineBufferManagerModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineBufferManagerModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Bookmark manager mode
      EditorColorPairIndex.statusLineBookmarkManagerMode:
        makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineBookmarkManagerModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineBookmarkManagerModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Backup manager mode
      EditorColorPairIndex.statusLineBackupManagerMode:
        makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineBackupManagerModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineBackupManagerModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Recovery manager mode
      EditorColorPairIndex.statusLineRecoveryManagerMode:
        makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineRecoveryManagerModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineRecoveryManagerModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Diff viewer mode
      EditorColorPairIndex.statusLineDiffViewerMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineDiffViewerModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineDiffViewerModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Recent file mode
      EditorColorPairIndex.statusLineRecentFileMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineRecentFileModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineRecentFileModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Debug mode
      EditorColorPairIndex.statusLineDebugMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineDebugModeLabel: makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineDebugModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Configuration mode
      EditorColorPairIndex.statusLineConfigMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineConfigModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineConfigModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - References mode
      EditorColorPairIndex.statusLineReferencesMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineReferencesModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineReferencesModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Document symbol mode
      EditorColorPairIndex.statusLineDocumentSymbolMode:
        makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineDocumentSymbolModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineDocumentSymbolModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Call hierarchy mode
      EditorColorPairIndex.statusLineCallHierarchyMode:
        makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineCallHierarchyModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineCallHierarchyModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Terminal mode
      EditorColorPairIndex.statusLineTerminalMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineTerminalModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineTerminalModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - File tree mode
      EditorColorPairIndex.statusLineFileTreeMode: makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineFileTreeModeLabel:
        makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.statusLineFileTreeModeInactive:
        makeColorPair("#000000", "#a8a854"),

      # Status line - Git info
      EditorColorPairIndex.statusLineGitChangedLines:
        makeColorPair("#ffffff", "#8a8a8a"),
      EditorColorPairIndex.statusLineGitBranch: makeColorPair("#ffffff", "#8a8a8a"),

      # Tab line
      EditorColorPairIndex.tab: makeColorPair("#000000", "#8a8a8a"),
      EditorColorPairIndex.currentTab: makeColorPair("#ffffff", "#0067c0"),

      # Command line
      EditorColorPairIndex.commandLine: makeColorPair("#ff0000", "#ffffff"),

      # Messages
      EditorColorPairIndex.errorMessage: makeColorPair("#ff0000", "#ffffff"),
      EditorColorPairIndex.warnMessage: makeColorPair("#8f8000", "#ffffff"),

      # Search result
      EditorColorPairIndex.searchResult: makeColorPair("#000000", "#ff0000"),
      EditorColorPairIndex.findCharMatch: makeColorPair("#000000", "#ff5500"),

      # Visual mode selection
      EditorColorPairIndex.selectArea: makeColorPair("#000000", "#add6ff"),

      # Syntax highlighting - Core
      EditorColorPairIndex.keyword: makeColorPair("#00804d", "#ffffff"),
      EditorColorPairIndex.functionName: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.typeName: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.boolean: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.specialVar: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.builtin: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.charLit: makeColorPair("#800080", "#ffffff"),
      EditorColorPairIndex.stringLit: makeColorPair("#800080", "#ffffff"),
      EditorColorPairIndex.binNumber: makeColorPair("#008080", "#ffffff"),
      EditorColorPairIndex.decNumber: makeColorPair("#008080", "#ffffff"),
      EditorColorPairIndex.floatNumber: makeColorPair("#008080", "#ffffff"),
      EditorColorPairIndex.hexNumber: makeColorPair("#008080", "#ffffff"),
      EditorColorPairIndex.octNumber: makeColorPair("#008080", "#ffffff"),
      EditorColorPairIndex.comment: makeColorPair("#808080", "#ffffff"),
      EditorColorPairIndex.longComment: makeColorPair("#808080", "#ffffff"),
      EditorColorPairIndex.docComment: makeColorPair("#606060", "#ffffff"),
      EditorColorPairIndex.docLongComment: makeColorPair("#606060", "#ffffff"),
      EditorColorPairIndex.whitespace: makeColorPair("#808080", "#ffffff"),
      EditorColorPairIndex.preprocessor: makeColorPair("#808080", "#ffffff"),
      EditorColorPairIndex.pragma: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.identifier: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.table: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.date: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.logError: makeColorPair("#cc0000", "#ffffff"),
      EditorColorPairIndex.logWarning: makeColorPair("#b8860b", "#ffffff"),
      EditorColorPairIndex.logInfo: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.logUuid: makeColorPair("#008080", "#ffffff"),
      EditorColorPairIndex.operator: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.property: makeColorPair("#00728f", "#ffffff"),

      # Syntax highlighting - Markdown
      EditorColorPairIndex.markdownCodeBlock: makeColorPair("#1e1e1e", "#e8e8e8"),
      EditorColorPairIndex.markdownHeading: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.markdownCode: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.markdownLinkUrl: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.markdownListMarker: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.markdownFrontmatter: makeColorPair("#808080", "#ffffff"),

      # Syntax highlighting - Extended (LSP semantic tokens)
      EditorColorPairIndex.namespace: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.className: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.enumName: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.enumMember: makeColorPair("#008080", "#ffffff"),
      EditorColorPairIndex.interfaceName: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.typeParameter: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.parameter: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.variable: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.lspString: makeColorPair("#800080", "#ffffff"),
      EditorColorPairIndex.event: makeColorPair("#00728f", "#ffffff"),
      EditorColorPairIndex.function: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.`method`: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.`macro`: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.regexp: makeColorPair("#800080", "#ffffff"),
      EditorColorPairIndex.decorator: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.angle: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.arithmetic: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.attribute: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.attributeBracket: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.bitwise: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.brace: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.bracket: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.builtinAttribute: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.builtinType: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.colon: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.comma: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.comparison: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.constParameter: makeColorPair("#0087af", "#ffffff"),
      EditorColorPairIndex.derive: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.deriveHelper: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.dot: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.escapeSequence: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.invalidEscapeSequence: makeColorPair("#ff0000", "#ffffff"),
      EditorColorPairIndex.formatSpecifier: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.generic: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.label: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.lifetime: makeColorPair("#0087af", "#ffffff"),
      EditorColorPairIndex.logical: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.macroBang: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.parenthesis: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.punctuation: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.selfKeyword: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.selfTypeKeyword: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.semicolon: makeColorPair("#000000", "#ffffff"),
      EditorColorPairIndex.typeAlias: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.toolModule: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.union: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.unresolvedReference: makeColorPair("#000000", "#ffffff"),

      # LSP features
      EditorColorPairIndex.inlayHint: makeColorPair("#808080", "#ffffff"),
      EditorColorPairIndex.codeLens: makeColorPair("#808080", "#ffffff"),

      # Filer mode
      EditorColorPairIndex.currentFile: makeColorPair("#000000", "#09aefa"),
      EditorColorPairIndex.file: makeColorPair("#000000", "#ffffff"),

      # Popup window
      EditorColorPairIndex.popupWindow: makeColorPair("#000000", "#808080"),
      EditorColorPairIndex.popupWinCurrentLine: makeColorPair("#000000", "#09aefa"),
      EditorColorPairIndex.popupWindowBorder: makeColorPair("#4d4d4d", "#808080"),
      EditorColorPairIndex.popupWindowDetail: makeColorPair("#202020", "#808080"),
      EditorColorPairIndex.popupWindowScrollBar: makeColorPair("#0000c0", "#808080"),
      EditorColorPairIndex.popupWindowActiveParameter:
        makeColorPair("#ffff00", "#808080"),
      EditorColorPairIndex.popupWindowMatch: makeColorPair("#ffff00", "#808080"),
      # Bold, as no color readable on the row differs much from its black text
      EditorColorPairIndex.popupWindowMatchSel: ColorPair(
        foreground: ThemeColor(rgb: rgb("#0000c0")),
        background: ThemeColor(rgb: rgb("#09aefa")),
        bold: true,
      ),

      # Picker: each set from the entry it falls back to, by withPickerLinks
      EditorColorPairIndex.picker: ColorPair(),
      EditorColorPairIndex.pickerBorder: ColorPair(),
      EditorColorPairIndex.pickerTitle: ColorPair(),
      EditorColorPairIndex.pickerSelection: ColorPair(),
      EditorColorPairIndex.pickerMatch: ColorPair(),
      EditorColorPairIndex.pickerMatchSel: ColorPair(),
      EditorColorPairIndex.pickerDetail: ColorPair(),
      EditorColorPairIndex.pickerPreview: ColorPair(),
      EditorColorPairIndex.pickerPreviewLine: ColorPair(),
      EditorColorPairIndex.pickerPreviewMatch: ColorPair(),

      # Notification popup
      EditorColorPairIndex.notificationPopupInfo: makeColorPair("#000000", "#d0d0d0"),
      EditorColorPairIndex.notificationPopupInfoBorder:
        makeColorPair("#808080", "#d0d0d0"),
      EditorColorPairIndex.notificationPopupWarning: makeColorPair("#000000", "#d0d0d0"),
      EditorColorPairIndex.notificationPopupWarningBorder:
        makeColorPair("#b8860b", "#d0d0d0"),
      EditorColorPairIndex.notificationPopupError: makeColorPair("#000000", "#d0d0d0"),
      EditorColorPairIndex.notificationPopupErrorBorder:
        makeColorPair("#cc0000", "#d0d0d0"),

      # Highlighting
      EditorColorPairIndex.replaceText: makeColorPair("#000000", "#ff0000"),
      EditorColorPairIndex.yankHighlight: makeColorPair("#000000", "#ffd700"),
      EditorColorPairIndex.parenPair: makeColorPair("#000000", "#808080"),
      EditorColorPairIndex.currentWord: makeColorPair("#000000", "#808080"),
      EditorColorPairIndex.snippetTabStop: makeColorPair("#000000", "#e6d0f5"),
      EditorColorPairIndex.highlightFullWidthSpace: makeColorPair("#ffffff", "#ff0000"),
      EditorColorPairIndex.highlightTrailingSpaces: makeColorPair("#ffffff", "#ff0000"),
      EditorColorPairIndex.reservedWord: makeColorPair("#ffffff", "#808080"),

      # Syntax checker
      EditorColorPairIndex.syntaxCheckInfo: makeColorPair("#1a85ff", "#ffffff"),
      EditorColorPairIndex.syntaxCheckHint: makeColorPair("#6f42c1", "#ffffff"),
      EditorColorPairIndex.syntaxCheckWarn: makeColorPair("#8f8000", "#ffffff"),
      EditorColorPairIndex.syntaxCheckErr: makeColorPair("#ff0000", "#ffffff"),

      # Git
      EditorColorPairIndex.gitConflict: makeColorPair("#000000", "#ffdcdc"),
      EditorColorPairIndex.gitConflictMarker: makeColorPair("#ffffff", "#d73a49"),
      EditorColorPairIndex.gitConflictOurs: makeColorPair("#000000", "#f2dfff"),
      EditorColorPairIndex.gitConflictBase: makeColorPair("#000000", "#fff5d7"),
      EditorColorPairIndex.gitConflictTheirs: makeColorPair("#000000", "#dcefff"),

      # Backup manager
      EditorColorPairIndex.backupManagerCurrentLine: makeColorPair("#000000", "#ff0087"),

      # Recovery manager
      EditorColorPairIndex.recoveryManagerCurrentLine:
        makeColorPair("#000000", "#ff0087"),

      # Diff viewer
      EditorColorPairIndex.diffViewerAddedLine: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.diffViewerDeletedLine: makeColorPair("#ff0000", "#ffffff"),

      # Configuration mode
      EditorColorPairIndex.configModeCurrentLine: makeColorPair("#000000", "#ff0087"),

      # Current line background
      EditorColorPairIndex.currentLineBg: makeColorPair("#dadada", "#eeeeee"),
      EditorColorPairIndex.currentColumnBg: makeColorPair("#dadada", "#eeeeee"),
      EditorColorPairIndex.foldingLine: makeColorPair("#808080", "#ededed"),

      # Side bar
      EditorColorPairIndex.sidebarGitAddedSign: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.sidebarGitDeletedSign: makeColorPair("#ff0000", "#ffffff"),
      EditorColorPairIndex.sidebarGitChangedSign: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.sidebarGitConflictSign: makeColorPair("#d73a49", "#ffffff"),
      EditorColorPairIndex.sidebarSyntaxCheckInfoSign:
        makeColorPair("#1a85ff", "#ffffff"),
      EditorColorPairIndex.sidebarSyntaxCheckHintSign:
        makeColorPair("#6f42c1", "#ffffff"),
      EditorColorPairIndex.sidebarSyntaxCheckWarnSign:
        makeColorPair("#8f8000", "#ffffff"),
      EditorColorPairIndex.sidebarSyntaxCheckErrSign:
        makeColorPair("#ff0000", "#ffffff"),
      EditorColorPairIndex.sidebarBookmarkSign: makeColorPair("#0087af", "#ffffff"),

      # Viewer common colors
      EditorColorPairIndex.viewerHeader: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.viewerSelectedLine: makeColorPair("#ffffff", "#0067c0"),
      EditorColorPairIndex.viewerEmptyMessage: makeColorPair("#808080", "#ffffff"),

      # Filer mode specific
      EditorColorPairIndex.filerDirectory: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.filerSymlink: makeColorPair("#008080", "#ffffff"),
      EditorColorPairIndex.filerSymlinkDir: makeColorPair("#800080", "#ffffff"),
      EditorColorPairIndex.filerHiddenFile: makeColorPair("#808080", "#ffffff"),
      EditorColorPairIndex.filerExecutable: makeColorPair("#008000", "#ffffff"),

      # Buffer manager specific
      EditorColorPairIndex.bufferManagerActive: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.bufferManagerModified: makeColorPair("#8f8000", "#ffffff"),

      # Configuration mode specific
      EditorColorPairIndex.configModeSection: makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.configModeEditMode: makeColorPair("#000000", "#d7af00"),
      EditorColorPairIndex.configModePopupBg: makeColorPair("#000000", "#e0e0e0"),
      EditorColorPairIndex.configModePopupSelected: makeColorPair("#ffffff", "#0067c0"),

      # Diff viewer specific
      EditorColorPairIndex.diffViewerHeader: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.diffViewerMeta: makeColorPair("#805000", "#ffffff"),
      EditorColorPairIndex.diffViewerAddedWord: makeColorPairTermDefaultFg("#a8f0b8"),
      EditorColorPairIndex.diffViewerDeletedWord: makeColorPairTermDefaultFg("#ffc4c9"),
      EditorColorPairIndex.diffViewerAddedLineBg: makeColorPairTermDefaultFg("#e6ffec"),
      EditorColorPairIndex.diffViewerDeletedLineBg:
        makeColorPairTermDefaultFg("#ffebe9"),
      EditorColorPairIndex.diffViewerFiller: makeColorPair("#808080", "#ededed"),

      # Other viewers
      EditorColorPairIndex.recentFileMissing: makeColorPair("#808080", "#ffffff"),
      EditorColorPairIndex.debugViewerSectionHeader: makeColorPair("#0040ff", "#ffffff"),
      EditorColorPairIndex.referencesViewerHeader: makeColorPair("#0067c0", "#ffffff"),
      EditorColorPairIndex.documentSymbolViewerHeader:
        makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.callHierarchyViewerHeader:
        makeColorPair("#008000", "#ffffff"),
      EditorColorPairIndex.helpViewerSectionHeader: makeColorPair("#0040ff", "#ffffff"),

      # Indentation guide
      EditorColorPairIndex.indentationLine: makeColorPair("#bcbcbc", "#ffffff"),
      EditorColorPairIndex.invalidByte: makeColorPair("#cc0000", "#ffffff"),

      # Scroll bar
      EditorColorPairIndex.scrollBarThumb: makeColorPair("#9e9e9e", "#9e9e9e"),
      EditorColorPairIndex.scrollBarTrack: makeColorPair("#d0d0d0", "#ffffff"),

      # LSP document highlight
      EditorColorPairIndex.documentHighlightText: makeColorPairTermDefaultFg("#dbe6f6"),
      EditorColorPairIndex.documentHighlightRead: makeColorPairTermDefaultFg("#d6efd6"),
      EditorColorPairIndex.documentHighlightWrite: makeColorPairTermDefaultFg("#f6dcdc"),

      # Temporary message area
      EditorColorPairIndex.tempMessageBorder: makeColorPairTermDefaultFg("#8a8a8a"),
    ]
  )
  .withPreviewBg("#ffffff")

const DiffViewerTints* = [
  EditorColorPairIndex.diffViewerAddedWord, EditorColorPairIndex.diffViewerDeletedWord,
  EditorColorPairIndex.diffViewerAddedLineBg,
  EditorColorPairIndex.diffViewerDeletedLineBg, EditorColorPairIndex.diffViewerFiller,
]
  ## The diff viewer's tints. It paints them as backgrounds and blank filler, so
  ## they have no text of their own and a theme cannot set `italic` or `bold` on
  ## them.

proc isLightColor*(c: Rgb): bool =
  ## W3C perceived-brightness test.
  (c.red.int * 299 + c.green.int * 587 + c.blue.int * 114) div 1000 > 128

proc drawsOnLightSurface(colors: ThemeColors): bool =
  ## Whether the editor paints on a light surface. With a `termDefault`
  ## background the terminal color is unknown, so a dark explicit foreground is
  ## the only remaining signal. With both at the default, assume dark.
  let
    bg = colors[EditorColorPairIndex.default].background.rgb
    fg = colors[EditorColorPairIndex.default].foreground.rgb
  if bg != TerminalDefaultRgb:
    return isLightColor(bg)
  if fg != TerminalDefaultRgb:
    return not isLightColor(fg)
  false

proc adaptDiffTintsToBackground*(
    colors: var ThemeColors, explicit: set[EditorColorPairIndex] = {}
) =
  ## The diff viewer marks lines with a background alone, so the bundled dark
  ## tints are unreadable on a light theme. Take the bundled light theme's when
  ## the theme draws on a light surface and left the tints at their defaults.
  ## Entries in `explicit` were set by the theme and stay as they are.
  if not colors.drawsOnLightSurface():
    return
  for index in DiffViewerTints:
    if index notin explicit and colors[index] == DefaultColors[index]:
      colors[index] = LightColors[index]

proc initDefaultTheme*() =
  ## Initialize the theme with the default theme's colors.
  setThemeColors(OneDarkColors)

# Initialize the global theme to the default theme at module load. The
# `themeColors` global lives in `color.nim`, which cannot reference
# `OneDarkColors` here without an import cycle, so it is zero-initialized
# (every channel 0 -> all-black `#000000`). Anything drawn before `initTheme`
# runs, as in a test or tooling, would otherwise be black on black.
initDefaultTheme()
