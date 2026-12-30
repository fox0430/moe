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

## Color system for moe editor
##
## This module provides RGB color handling, theme color definitions,
## and conversion utilities for the editor's color scheme.

import std/[math, sequtils, strutils, strformat, options]

import pkg/results

import celina_backend as celina

type
  ColorModeKind* = enum
    ## Color mode for terminal output
    cmk8color ## 8 basic ANSI colors (0-7)
    cmk16color ## 16 ANSI colors (0-15, includes bright)
    cmk256color ## 256-color palette
    cmk24bit ## True color (24-bit RGB)
    cmkNone ## No colors (terminal defaults only)

  ## RGB color with values 0-255. -1 indicates terminal default color.
  Rgb* = object
    red*, green*, blue*: int16

  RgbPair* = object
    foreground*, background*: Rgb

  ## All editor color pair indices for UI elements and syntax highlighting
  EditorColorPairIndex* = enum
    # Basic
    default
    lineNum
    currentLineNum
    sidebarSessionModifiedSign
    sidebarSessionInsertedSign

    # Status line - Normal mode
    statusLineNormalMode
    statusLineNormalModeLabel
    statusLineNormalModeInactive

    # Status line - Insert mode
    statusLineInsertMode
    statusLineInsertModeLabel
    statusLineInsertModeInactive

    # Status line - Visual mode
    statusLineVisualMode
    statusLineVisualModeLabel
    statusLineVisualModeInactive

    # Status line - Replace mode
    statusLineReplaceMode
    statusLineReplaceModeLabel
    statusLineReplaceModeInactive

    # Status line - Filer mode
    statusLineFilerMode
    statusLineFilerModeLabel
    statusLineFilerModeInactive

    # Status line - Command mode
    statusLineExMode
    statusLineExModeLabel
    statusLineExModeInactive

    # Status line - Log viewer mode
    statusLineLogViewerMode
    statusLineLogViewerModeLabel
    statusLineLogViewerModeInactive

    # Status line - Help mode
    statusLineHelpMode
    statusLineHelpModeLabel
    statusLineHelpModeInactive

    # Status line - Buffer manager mode
    statusLineBufferManagerMode
    statusLineBufferManagerModeLabel
    statusLineBufferManagerModeInactive

    # Status line - Bookmark manager mode
    statusLineBookmarkManagerMode
    statusLineBookmarkManagerModeLabel
    statusLineBookmarkManagerModeInactive

    # Status line - Backup manager mode
    statusLineBackupManagerMode
    statusLineBackupManagerModeLabel
    statusLineBackupManagerModeInactive

    # Status line - Recovery manager mode
    statusLineRecoveryManagerMode
    statusLineRecoveryManagerModeLabel
    statusLineRecoveryManagerModeInactive

    # Status line - Diff viewer mode
    statusLineDiffViewerMode
    statusLineDiffViewerModeLabel
    statusLineDiffViewerModeInactive

    # Status line - Recent file mode
    statusLineRecentFileMode
    statusLineRecentFileModeLabel
    statusLineRecentFileModeInactive

    # Status line - Debug mode
    statusLineDebugMode
    statusLineDebugModeLabel
    statusLineDebugModeInactive

    # Status line - Configuration mode
    statusLineConfigMode
    statusLineConfigModeLabel
    statusLineConfigModeInactive

    # Status line - References mode
    statusLineReferencesMode
    statusLineReferencesModeLabel
    statusLineReferencesModeInactive

    # Status line - Document symbol mode
    statusLineDocumentSymbolMode
    statusLineDocumentSymbolModeLabel
    statusLineDocumentSymbolModeInactive

    # Status line - Call hierarchy mode
    statusLineCallHierarchyMode
    statusLineCallHierarchyModeLabel
    statusLineCallHierarchyModeInactive

    # Status line - Terminal mode
    statusLineTerminalMode
    statusLineTerminalModeLabel
    statusLineTerminalModeInactive

    # Status line - File tree mode
    statusLineFileTreeMode
    statusLineFileTreeModeLabel
    statusLineFileTreeModeInactive

    # Status line - Git info
    statusLineGitChangedLines
    statusLineGitBranch

    # Tab line
    tab
    currentTab

    # Command line
    commandLine

    # Messages
    errorMessage
    warnMessage

    # Search result
    searchResult
    # Find character match highlight (f/F/t/T)
    findCharMatch

    # Visual mode selection
    selectArea

    # Syntax highlighting - Core
    keyword
    functionName
    typeName
    boolean
    specialVar
    builtin
    charLit
    stringLit
    binNumber
    decNumber
    floatNumber
    hexNumber
    octNumber
    comment
    longComment
    docComment
    docLongComment
    whitespace
    preprocessor
    pragma
    identifier
    table
    date
    logError
    logWarning
    logInfo
    logUuid
    operator
    property

    # Syntax highlighting - Markdown
    markdownCodeBlock
    markdownHeading
    markdownCode
    markdownLinkUrl
    markdownListMarker
    markdownFrontmatter

    # Syntax highlighting - Extended (LSP semantic tokens)
    namespace
    className
    enumName
    enumMember
    interfaceName
    typeParameter
    parameter
    variable
    lspString
    event
    function
    `method`
    `macro`
    regexp
    decorator
    angle
    arithmetic
    attribute
    attributeBracket
    bitwise
    brace
    bracket
    builtinAttribute
    builtinType
    colon
    comma
    comparison
    constParameter
    derive
    deriveHelper
    dot
    escapeSequence
    invalidEscapeSequence
    formatSpecifier
    generic
    label
    lifetime
    logical
    macroBang
    parenthesis
    punctuation
    selfKeyword
    selfTypeKeyword
    semicolon
    typeAlias
    toolModule
    union
    unresolvedReference

    # LSP features
    inlayHint
    codeLens

    # Filer mode
    currentFile
    file

    # Popup window
    popupWindow
    popupWinCurrentLine
    popupWindowBorder
    popupWindowDetail
    popupWindowScrollBar
    popupWindowActiveParameter
    popupWindowMatch
    popupWindowMatchSel

    # Picker
    picker
    pickerBorder
    pickerTitle
    pickerSelection
    pickerMatch
    pickerMatchSel
    pickerDetail
    pickerPreview
    pickerPreviewLine
    pickerPreviewMatch

    # Notification popup
    notificationPopupInfo
    notificationPopupInfoBorder
    notificationPopupWarning
    notificationPopupWarningBorder
    notificationPopupError
    notificationPopupErrorBorder

    # Highlighting
    replaceText
    yankHighlight
    parenPair
    currentWord
    snippetTabStop
    highlightFullWidthSpace
    highlightTrailingSpaces
    reservedWord

    # Syntax checker
    syntaxCheckInfo
    syntaxCheckHint
    syntaxCheckWarn
    syntaxCheckErr

    # Git
    gitConflict
    gitConflictMarker
    gitConflictOurs
    gitConflictBase
    gitConflictTheirs

    # Backup manager
    backupManagerCurrentLine

    # Recovery manager
    recoveryManagerCurrentLine

    # Diff viewer
    diffViewerAddedLine
    diffViewerDeletedLine

    # Configuration mode
    configModeCurrentLine

    # Current line background
    currentLineBg
    # Current column background
    currentColumnBg
    foldingLine

    # Side bar
    sidebarGitAddedSign
    sidebarGitDeletedSign
    sidebarGitChangedSign
    sidebarGitConflictSign
    sidebarSyntaxCheckInfoSign
    sidebarSyntaxCheckHintSign
    sidebarSyntaxCheckWarnSign
    sidebarSyntaxCheckErrSign
    sidebarBookmarkSign

    # Viewer common colors
    viewerHeader
    viewerSelectedLine
    viewerEmptyMessage

    # Filer mode specific
    filerDirectory
    filerSymlink
    filerSymlinkDir
    filerHiddenFile
    filerExecutable

    # Buffer manager specific
    bufferManagerActive
    bufferManagerModified

    # Configuration mode specific
    configModeSection
    configModeEditMode
    configModePopupBg
    configModePopupSelected

    # Diff viewer specific
    diffViewerHeader
    diffViewerMeta
    diffViewerAddedWord
    diffViewerDeletedWord
    diffViewerAddedLineBg
    diffViewerDeletedLineBg
    diffViewerFiller

    # Other viewers
    recentFileMissing
    debugViewerSectionHeader
    referencesViewerHeader
    documentSymbolViewerHeader
    callHierarchyViewerHeader
    helpViewerSectionHeader

    # Indentation guide
    indentationLine

    # Byte that does not decode, drawn as <e3>
    invalidByte

    # Scroll bar
    scrollBarThumb
    scrollBarTrack

    # LSP document highlight (textDocument/documentHighlight)
    documentHighlightText
    documentHighlightRead
    documentHighlightWrite

    # Temporary message area (Vim-like :jumps output)
    tempMessageBorder

  ## A single color with RGB value
  ThemeColor* = object
    rgb*: Rgb

  ## A foreground/background color pair
  ColorPair* = object
    foreground*: ThemeColor
    background*: ThemeColor
    italic*: bool ## Whether the text is drawn in italics, if the terminal has them
    bold*: bool ## Whether the text is drawn in bold

  ## All theme colors indexed by EditorColorPairIndex
  ThemeColors* = array[EditorColorPairIndex, ColorPair]

const
  EditorColorPairDocDescription*: array[EditorColorPairIndex, string] = [
    ## Human-readable description for each color pair, used by
    ## `tools/gen_config_docs.nim` to render the Color table in
    ## `documents/configfile.md`. Every enum member must have an entry —
    ## adding a new variant without a description triggers a compile error
    ## here, so undocumented theme colors cannot ship silently.
    EditorColorPairIndex.default: "Editor default text and background colors",
    EditorColorPairIndex.lineNum: "Line number gutter",
    EditorColorPairIndex.currentLineNum: "Current line number highlight",
    EditorColorPairIndex.sidebarSessionModifiedSign: "Sidebar: modified line sign",
    EditorColorPairIndex.sidebarSessionInsertedSign: "Sidebar: inserted line sign",
    EditorColorPairIndex.statusLineNormalMode: "Status line in Normal mode (active)",
    EditorColorPairIndex.statusLineNormalModeLabel:
      "Status line mode label in Normal mode",
    EditorColorPairIndex.statusLineNormalModeInactive:
      "Status line in Normal mode (inactive)",
    EditorColorPairIndex.statusLineInsertMode: "Status line in Insert mode (active)",
    EditorColorPairIndex.statusLineInsertModeLabel:
      "Status line mode label in Insert mode",
    EditorColorPairIndex.statusLineInsertModeInactive:
      "Status line in Insert mode (inactive)",
    EditorColorPairIndex.statusLineVisualMode: "Status line in Visual mode (active)",
    EditorColorPairIndex.statusLineVisualModeLabel:
      "Status line mode label in Visual mode",
    EditorColorPairIndex.statusLineVisualModeInactive:
      "Status line in Visual mode (inactive)",
    EditorColorPairIndex.statusLineReplaceMode: "Status line in Replace mode (active)",
    EditorColorPairIndex.statusLineReplaceModeLabel:
      "Status line mode label in Replace mode",
    EditorColorPairIndex.statusLineReplaceModeInactive:
      "Status line in Replace mode (inactive)",
    EditorColorPairIndex.statusLineFilerMode: "Status line in Filer mode (active)",
    EditorColorPairIndex.statusLineFilerModeLabel:
      "Status line mode label in Filer mode",
    EditorColorPairIndex.statusLineFilerModeInactive:
      "Status line in Filer mode (inactive)",
    EditorColorPairIndex.statusLineExMode: "Status line in Command mode (active)",
    EditorColorPairIndex.statusLineExModeLabel: "Status line mode label in Command mode",
    EditorColorPairIndex.statusLineExModeInactive:
      "Status line in Command mode (inactive)",
    EditorColorPairIndex.statusLineLogViewerMode:
      "Status line in Log viewer mode (active)",
    EditorColorPairIndex.statusLineLogViewerModeLabel:
      "Status line mode label in Log viewer mode",
    EditorColorPairIndex.statusLineLogViewerModeInactive:
      "Status line in Log viewer mode (inactive)",
    EditorColorPairIndex.statusLineHelpMode: "Status line in Help mode (active)",
    EditorColorPairIndex.statusLineHelpModeLabel: "Status line mode label in Help mode",
    EditorColorPairIndex.statusLineHelpModeInactive:
      "Status line in Help mode (inactive)",
    EditorColorPairIndex.statusLineBufferManagerMode:
      "Status line in Buffer manager mode (active)",
    EditorColorPairIndex.statusLineBufferManagerModeLabel:
      "Status line mode label in Buffer manager mode",
    EditorColorPairIndex.statusLineBufferManagerModeInactive:
      "Status line in Buffer manager mode (inactive)",
    EditorColorPairIndex.statusLineBookmarkManagerMode:
      "Status line in Bookmark manager mode (active)",
    EditorColorPairIndex.statusLineBookmarkManagerModeLabel:
      "Status line mode label in Bookmark manager mode",
    EditorColorPairIndex.statusLineBookmarkManagerModeInactive:
      "Status line in Bookmark manager mode (inactive)",
    EditorColorPairIndex.statusLineBackupManagerMode:
      "Status line in Backup manager mode (active)",
    EditorColorPairIndex.statusLineBackupManagerModeLabel:
      "Status line mode label in Backup manager mode",
    EditorColorPairIndex.statusLineBackupManagerModeInactive:
      "Status line in Backup manager mode (inactive)",
    EditorColorPairIndex.statusLineRecoveryManagerMode:
      "Status line in Recovery manager mode (active)",
    EditorColorPairIndex.statusLineRecoveryManagerModeLabel:
      "Status line mode label in Recovery manager mode",
    EditorColorPairIndex.statusLineRecoveryManagerModeInactive:
      "Status line in Recovery manager mode (inactive)",
    EditorColorPairIndex.statusLineDiffViewerMode:
      "Status line in Diff viewer mode (active)",
    EditorColorPairIndex.statusLineDiffViewerModeLabel:
      "Status line mode label in Diff viewer mode",
    EditorColorPairIndex.statusLineDiffViewerModeInactive:
      "Status line in Diff viewer mode (inactive)",
    EditorColorPairIndex.statusLineRecentFileMode:
      "Status line in Recent file mode (active)",
    EditorColorPairIndex.statusLineRecentFileModeLabel:
      "Status line mode label in Recent file mode",
    EditorColorPairIndex.statusLineRecentFileModeInactive:
      "Status line in Recent file mode (inactive)",
    EditorColorPairIndex.statusLineDebugMode: "Status line in Debug mode (active)",
    EditorColorPairIndex.statusLineDebugModeLabel:
      "Status line mode label in Debug mode",
    EditorColorPairIndex.statusLineDebugModeInactive:
      "Status line in Debug mode (inactive)",
    EditorColorPairIndex.statusLineConfigMode:
      "Status line in Configuration mode (active)",
    EditorColorPairIndex.statusLineConfigModeLabel:
      "Status line mode label in Configuration mode",
    EditorColorPairIndex.statusLineConfigModeInactive:
      "Status line in Configuration mode (inactive)",
    EditorColorPairIndex.statusLineReferencesMode:
      "Status line in References mode (active)",
    EditorColorPairIndex.statusLineReferencesModeLabel:
      "Status line mode label in References mode",
    EditorColorPairIndex.statusLineReferencesModeInactive:
      "Status line in References mode (inactive)",
    EditorColorPairIndex.statusLineDocumentSymbolMode:
      "Status line in Document symbol mode (active)",
    EditorColorPairIndex.statusLineDocumentSymbolModeLabel:
      "Status line mode label in Document symbol mode",
    EditorColorPairIndex.statusLineDocumentSymbolModeInactive:
      "Status line in Document symbol mode (inactive)",
    EditorColorPairIndex.statusLineCallHierarchyMode:
      "Status line in Call hierarchy mode (active)",
    EditorColorPairIndex.statusLineCallHierarchyModeLabel:
      "Status line mode label in Call hierarchy mode",
    EditorColorPairIndex.statusLineCallHierarchyModeInactive:
      "Status line in Call hierarchy mode (inactive)",
    EditorColorPairIndex.statusLineTerminalMode: "Status line in Terminal mode (active)",
    EditorColorPairIndex.statusLineTerminalModeLabel:
      "Status line mode label in Terminal mode",
    EditorColorPairIndex.statusLineTerminalModeInactive:
      "Status line in Terminal mode (inactive)",
    EditorColorPairIndex.statusLineFileTreeMode:
      "Status line in File tree mode (active)",
    EditorColorPairIndex.statusLineFileTreeModeLabel:
      "Status line mode label in File tree mode",
    EditorColorPairIndex.statusLineFileTreeModeInactive:
      "Status line in File tree mode (inactive)",
    EditorColorPairIndex.statusLineGitChangedLines:
      "Status line git changed-lines counter",
    EditorColorPairIndex.statusLineGitBranch: "Status line git branch name",
    EditorColorPairIndex.tab: "Tab title and tab page number in the tab line",
    EditorColorPairIndex.currentTab:
      "Current tab title and tab page number in the tab line",
    EditorColorPairIndex.commandLine: "Command line",
    EditorColorPairIndex.errorMessage: "Error message",
    EditorColorPairIndex.warnMessage: "Warning message",
    EditorColorPairIndex.searchResult: "Search result highlight",
    EditorColorPairIndex.findCharMatch: "f/F/t/T character match highlight",
    EditorColorPairIndex.selectArea: "Visual mode selection",
    EditorColorPairIndex.keyword: "Syntax: keyword",
    EditorColorPairIndex.functionName: "Syntax: function name",
    EditorColorPairIndex.typeName: "Syntax: type name",
    EditorColorPairIndex.boolean: "Syntax: boolean literal",
    EditorColorPairIndex.specialVar: "Syntax: special variable",
    EditorColorPairIndex.builtin: "Syntax: builtin",
    EditorColorPairIndex.charLit: "Syntax: character literal",
    EditorColorPairIndex.stringLit: "Syntax: string literal",
    EditorColorPairIndex.binNumber: "Syntax: binary number literal",
    EditorColorPairIndex.decNumber: "Syntax: decimal number literal",
    EditorColorPairIndex.floatNumber: "Syntax: floating-point number literal",
    EditorColorPairIndex.hexNumber: "Syntax: hexadecimal number literal",
    EditorColorPairIndex.octNumber: "Syntax: octal number literal",
    EditorColorPairIndex.comment: "Syntax: line comment",
    EditorColorPairIndex.longComment: "Syntax: block/long comment",
    EditorColorPairIndex.docComment: "Syntax: documentation comment",
    EditorColorPairIndex.docLongComment: "Syntax: long documentation comment",
    EditorColorPairIndex.whitespace: "Syntax: whitespace indicator",
    EditorColorPairIndex.preprocessor: "Syntax: preprocessor directive",
    EditorColorPairIndex.pragma: "Syntax: pragma",
    EditorColorPairIndex.identifier: "Syntax: identifier",
    EditorColorPairIndex.table: "Syntax: TOML table header",
    EditorColorPairIndex.date: "Syntax: date literal",
    EditorColorPairIndex.logError: "Log file error level",
    EditorColorPairIndex.logWarning: "Log file warning level",
    EditorColorPairIndex.logInfo: "Log file info/debug level",
    EditorColorPairIndex.logUuid: "Log file UUID",
    EditorColorPairIndex.operator: "Syntax: operator",
    EditorColorPairIndex.property: "Syntax: property",
    EditorColorPairIndex.markdownCodeBlock: "Markdown code block",
    EditorColorPairIndex.markdownHeading: "Markdown heading marker",
    EditorColorPairIndex.markdownCode: "Markdown inline code and code fence",
    EditorColorPairIndex.markdownLinkUrl: "Markdown link URL",
    EditorColorPairIndex.markdownListMarker: "Markdown list marker",
    EditorColorPairIndex.markdownFrontmatter: "Markdown frontmatter",
    EditorColorPairIndex.namespace: "LSP semantic token: namespace",
    EditorColorPairIndex.className: "LSP semantic token: class name",
    EditorColorPairIndex.enumName: "LSP semantic token: enum name",
    EditorColorPairIndex.enumMember: "LSP semantic token: enum member",
    EditorColorPairIndex.interfaceName: "LSP semantic token: interface name",
    EditorColorPairIndex.typeParameter: "LSP semantic token: type parameter",
    EditorColorPairIndex.parameter: "LSP semantic token: parameter",
    EditorColorPairIndex.variable: "LSP semantic token: variable",
    EditorColorPairIndex.lspString: "LSP semantic token: string",
    EditorColorPairIndex.event: "LSP semantic token: event",
    EditorColorPairIndex.function: "LSP semantic token: function",
    EditorColorPairIndex.`method`: "LSP semantic token: method",
    EditorColorPairIndex.`macro`: "LSP semantic token: macro",
    EditorColorPairIndex.regexp: "LSP semantic token: regular expression",
    EditorColorPairIndex.decorator: "LSP semantic token: decorator",
    EditorColorPairIndex.angle: "LSP semantic token: angle bracket",
    EditorColorPairIndex.arithmetic: "LSP semantic token: arithmetic operator",
    EditorColorPairIndex.attribute: "LSP semantic token: attribute",
    EditorColorPairIndex.attributeBracket: "LSP semantic token: attribute bracket",
    EditorColorPairIndex.bitwise: "LSP semantic token: bitwise operator",
    EditorColorPairIndex.brace: "LSP semantic token: brace",
    EditorColorPairIndex.bracket: "LSP semantic token: bracket",
    EditorColorPairIndex.builtinAttribute: "LSP semantic token: builtin attribute",
    EditorColorPairIndex.builtinType: "Syntax and LSP semantic token: builtin type",
    EditorColorPairIndex.colon: "LSP semantic token: colon",
    EditorColorPairIndex.comma: "LSP semantic token: comma",
    EditorColorPairIndex.comparison: "LSP semantic token: comparison operator",
    EditorColorPairIndex.constParameter: "LSP semantic token: const parameter",
    EditorColorPairIndex.derive: "LSP semantic token: derive",
    EditorColorPairIndex.deriveHelper: "LSP semantic token: derive helper",
    EditorColorPairIndex.dot: "LSP semantic token: dot",
    EditorColorPairIndex.escapeSequence: "LSP semantic token: escape sequence",
    EditorColorPairIndex.invalidEscapeSequence:
      "LSP semantic token: invalid escape sequence",
    EditorColorPairIndex.formatSpecifier: "LSP semantic token: format specifier",
    EditorColorPairIndex.generic: "LSP semantic token: generic",
    EditorColorPairIndex.label: "LSP semantic token: label",
    EditorColorPairIndex.lifetime: "LSP semantic token: lifetime",
    EditorColorPairIndex.logical: "LSP semantic token: logical operator",
    EditorColorPairIndex.macroBang: "LSP semantic token: macro bang (`!`)",
    EditorColorPairIndex.parenthesis: "LSP semantic token: parenthesis",
    EditorColorPairIndex.punctuation: "Syntax: punctuation",
    EditorColorPairIndex.selfKeyword: "LSP semantic token: `self` keyword",
    EditorColorPairIndex.selfTypeKeyword: "LSP semantic token: `Self` type keyword",
    EditorColorPairIndex.semicolon: "LSP semantic token: semicolon",
    EditorColorPairIndex.typeAlias: "LSP semantic token: type alias",
    EditorColorPairIndex.toolModule: "LSP semantic token: tool module",
    EditorColorPairIndex.union: "LSP semantic token: union",
    EditorColorPairIndex.unresolvedReference: "LSP semantic token: unresolved reference",
    EditorColorPairIndex.inlayHint: "LSP inlay hint",
    EditorColorPairIndex.codeLens: "LSP code lens",
    EditorColorPairIndex.currentFile: "Filer and file tree: selected entry",
    EditorColorPairIndex.file: "Filer and file tree: regular file entry",
    EditorColorPairIndex.popupWindow: "Pop-up window",
    EditorColorPairIndex.popupWinCurrentLine: "Pop-up window current line",
    EditorColorPairIndex.popupWindowBorder: "Pop-up window border",
    EditorColorPairIndex.popupWindowDetail: "Pop-up window detail text",
    EditorColorPairIndex.popupWindowScrollBar: "Pop-up window scroll indicator",
    EditorColorPairIndex.popupWindowActiveParameter:
      "Pop-up window active parameter (signature help)",
    EditorColorPairIndex.popupWindowMatch: "Pop-up window: characters a query matched",
    EditorColorPairIndex.popupWindowMatchSel:
      "Pop-up window: characters a query matched on the current line",
    EditorColorPairIndex.picker: "Picker: background, query and items",
    EditorColorPairIndex.pickerBorder: "Picker: border and rules",
    EditorColorPairIndex.pickerTitle: "Picker: titles on the border",
    EditorColorPairIndex.pickerSelection: "Picker: selected item",
    EditorColorPairIndex.pickerMatch:
      "Picker: characters the query or the live search matched",
    EditorColorPairIndex.pickerMatchSel:
      "Picker: characters the query or the live search matched in the selected item",
    EditorColorPairIndex.pickerDetail: "Picker: prompt mark, item count and notes",
    EditorColorPairIndex.pickerPreview: "Picker: preview background",
    EditorColorPairIndex.pickerPreviewLine: "Picker: the hit's line in the preview",
    EditorColorPairIndex.pickerPreviewMatch:
      "Picker: a match of the search in the preview",
    EditorColorPairIndex.notificationPopupInfo: "Notification popup: info body",
    EditorColorPairIndex.notificationPopupInfoBorder: "Notification popup: info border",
    EditorColorPairIndex.notificationPopupWarning: "Notification popup: warning body",
    EditorColorPairIndex.notificationPopupWarningBorder:
      "Notification popup: warning border",
    EditorColorPairIndex.notificationPopupError: "Notification popup: error body",
    EditorColorPairIndex.notificationPopupErrorBorder:
      "Notification popup: error border",
    EditorColorPairIndex.replaceText: "Replace command replacement text",
    EditorColorPairIndex.yankHighlight: "Text just yanked (Highlight.yank)",
    EditorColorPairIndex.parenPair: "Matching bracket pair highlight",
    EditorColorPairIndex.currentWord: "Other occurrences of the word under cursor",
    EditorColorPairIndex.snippetTabStop:
      "Active snippet tabstop placeholder (completion snippet Tab cycling)",
    EditorColorPairIndex.highlightFullWidthSpace: "Full-width space highlight",
    EditorColorPairIndex.highlightTrailingSpaces: "Trailing whitespace highlight",
    EditorColorPairIndex.reservedWord: "Reserved word highlight",
    EditorColorPairIndex.syntaxCheckInfo: "Syntax checker: info diagnostic",
    EditorColorPairIndex.syntaxCheckHint: "Syntax checker: hint diagnostic",
    EditorColorPairIndex.syntaxCheckWarn: "Syntax checker: warning diagnostic",
    EditorColorPairIndex.syntaxCheckErr: "Syntax checker: error diagnostic",
    EditorColorPairIndex.gitConflict:
      "Git conflict block (single-color fallback when gitConflictTwoColor = false)",
    EditorColorPairIndex.gitConflictMarker:
      "Git conflict marker lines (`<<<<<<<`, `|||||||`, `=======`, `>>>>>>>`)",
    EditorColorPairIndex.gitConflictOurs: "Git conflict: \"ours\" side",
    EditorColorPairIndex.gitConflictBase: "Git conflict: diff3 \"base\" side",
    EditorColorPairIndex.gitConflictTheirs: "Git conflict: \"theirs\" side",
    EditorColorPairIndex.backupManagerCurrentLine: "Backup manager: current line",
    EditorColorPairIndex.recoveryManagerCurrentLine: "Recovery manager: current line",
    EditorColorPairIndex.diffViewerAddedLine: "Diff file buffer: added line",
    EditorColorPairIndex.diffViewerDeletedLine: "Diff file buffer: deleted line",
    EditorColorPairIndex.configModeCurrentLine: "Configuration mode: current line",
    EditorColorPairIndex.currentLineBg: "Editor current line background (bg-only)",
    EditorColorPairIndex.currentColumnBg: "Editor current column background (bg-only)",
    EditorColorPairIndex.foldingLine: "Folded-region indicator line",
    EditorColorPairIndex.sidebarGitAddedSign: "Sidebar: git added sign",
    EditorColorPairIndex.sidebarGitDeletedSign: "Sidebar: git deleted sign",
    EditorColorPairIndex.sidebarGitChangedSign: "Sidebar: git changed sign",
    EditorColorPairIndex.sidebarGitConflictSign: "Sidebar: git conflict sign",
    EditorColorPairIndex.sidebarSyntaxCheckInfoSign: "Sidebar: syntax checker info sign",
    EditorColorPairIndex.sidebarSyntaxCheckHintSign: "Sidebar: syntax checker hint sign",
    EditorColorPairIndex.sidebarSyntaxCheckWarnSign:
      "Sidebar: syntax checker warning sign",
    EditorColorPairIndex.sidebarSyntaxCheckErrSign: "Sidebar: syntax checker error sign",
    EditorColorPairIndex.sidebarBookmarkSign: "Sidebar: bookmark sign",
    EditorColorPairIndex.viewerHeader: "Viewer common: header",
    EditorColorPairIndex.viewerSelectedLine: "Viewer common: selected line",
    EditorColorPairIndex.viewerEmptyMessage: "Viewer common: empty-state message",
    EditorColorPairIndex.filerDirectory: "Filer and file tree: directory entry",
    EditorColorPairIndex.filerSymlink: "Filer and file tree: symbolic link entry",
    EditorColorPairIndex.filerSymlinkDir:
      "Filer and file tree: symbolic link to directory",
    EditorColorPairIndex.filerHiddenFile: "Filer and file tree: hidden file entry",
    EditorColorPairIndex.filerExecutable: "Filer and file tree: executable file entry",
    EditorColorPairIndex.bufferManagerActive: "Buffer manager: active buffer",
    EditorColorPairIndex.bufferManagerModified: "Buffer manager: modified buffer",
    EditorColorPairIndex.configModeSection: "Configuration mode: section header",
    EditorColorPairIndex.configModeEditMode: "Configuration mode: edit mode indicator",
    EditorColorPairIndex.configModePopupBg: "Configuration mode: popup body and border",
    EditorColorPairIndex.configModePopupSelected:
      "Configuration mode: popup selected entry",
    EditorColorPairIndex.diffViewerHeader: "Diff viewer: header",
    EditorColorPairIndex.diffViewerMeta: "Diff viewer: metadata line",
    EditorColorPairIndex.diffViewerAddedWord:
      "Diff viewer: changed word background on added line",
    EditorColorPairIndex.diffViewerDeletedWord:
      "Diff viewer: changed word background on deleted line",
    EditorColorPairIndex.diffViewerAddedLineBg: "Diff viewer: added line background",
    EditorColorPairIndex.diffViewerDeletedLineBg: "Diff viewer: deleted line background",
    EditorColorPairIndex.diffViewerFiller: "Diff viewer: empty filler for side-by-side",
    EditorColorPairIndex.recentFileMissing: "Recent file mode: missing file entry",
    EditorColorPairIndex.debugViewerSectionHeader: "Debug viewer: section header",
    EditorColorPairIndex.referencesViewerHeader: "References viewer: header",
    EditorColorPairIndex.documentSymbolViewerHeader: "Document symbol viewer: header",
    EditorColorPairIndex.callHierarchyViewerHeader: "Call hierarchy viewer: header",
    EditorColorPairIndex.helpViewerSectionHeader: "Help viewer: section header",
    EditorColorPairIndex.indentationLine: "Indentation guide line",
    EditorColorPairIndex.invalidByte: "Byte that does not decode, shown as <e3>",
    EditorColorPairIndex.scrollBarThumb: "Scroll bar thumb (handle)",
    EditorColorPairIndex.scrollBarTrack: "Scroll bar track (background)",
    EditorColorPairIndex.documentHighlightText:
      "LSP document highlight: text occurrence",
    EditorColorPairIndex.documentHighlightRead: "LSP document highlight: read access",
    EditorColorPairIndex.documentHighlightWrite: "LSP document highlight: write access",
    EditorColorPairIndex.tempMessageBorder: "Temporary message area border",
  ]

  ## Terminal default RGB (-1 indicates use terminal default)
  TerminalDefaultRgb* = Rgb(red: -1, green: -1, blue: -1)

  ## Default terminal colors
  DefaultForegroundColor* = ThemeColor(rgb: TerminalDefaultRgb)
  DefaultBackgroundColor* = ThemeColor(rgb: TerminalDefaultRgb)

var globalColorMode* = cmk24bit ## Current color mode setting

proc rgbTo8Color*(r, g, b: int16): uint8 =
  ## Convert RGB to 8-color ANSI index (0-7).
  ## Uses threshold-based mapping to basic colors.
  ##
  ## ANSI 8 colors: black(0), red(1), green(2), yellow(3),
  ##                blue(4), magenta(5), cyan(6), white(7)

  # Threshold for considering a channel "on"
  const threshold = 128'i16

  # Map RGB channels to 3-bit color index
  let
    rBit = if r >= threshold: 1'u8 else: 0'u8
    gBit = if g >= threshold: 2'u8 else: 0'u8
    bBit = if b >= threshold: 4'u8 else: 0'u8

  result = rBit or gBit or bBit

proc rgbTo16Color*(r, g, b: int16): uint8 =
  ## Convert RGB to 16-color ANSI index (0-15).
  ## Colors 0-7 are normal, 8-15 are bright variants.
  ##
  ## ANSI 16 colors:
  ##   0: black,   1: red,     2: green,   3: yellow
  ##   4: blue,    5: magenta, 6: cyan,    7: white
  ##   8: bright black (gray), 9-15: bright variants

  # Calculate luminance (perceived brightness, 0-255 range)
  # Use int to avoid overflow: 255 * 587 = 149,685 exceeds int16 max
  let luminance = (r.int * 299 + g.int * 587 + b.int * 114) div 1000

  # Check for grayscale (R ≈ G ≈ B)
  let
    maxCh = max(max(r, g), b)
    minCh = min(min(r, g), b)
    isGrayscale = (maxCh - minCh) < 32

  if isGrayscale:
    # Map grayscale to 4 levels: black, dark gray, light gray, white
    if luminance < 64:
      return 0'u8 # Black
    elif luminance < 128:
      return 8'u8 # Bright black (dark gray)
    elif luminance < 192:
      return 7'u8 # White (actually light gray in most terminals)
    else:
      return 15'u8 # Bright white

  # For chromatic colors, use lower threshold to catch dark colors
  const threshold = 85'i16
  let
    rBit = if r >= threshold: 1'u8 else: 0'u8
    gBit = if g >= threshold: 2'u8 else: 0'u8
    bBit = if b >= threshold: 4'u8 else: 0'u8
    baseColor = rBit or gBit or bBit

  # Use bright variant if any channel is high
  if maxCh >= 192:
    result = baseColor + 8
  else:
    result = baseColor

const ColorBgOnlyEntries* = {
  EditorColorPairIndex.currentLineBg, EditorColorPairIndex.currentColumnBg,
  EditorColorPairIndex.pickerPreview, EditorColorPairIndex.pickerPreviewLine,
} ## Color pairs that only use their background.

const NoTextEntries* =
  ColorBgOnlyEntries + {
    EditorColorPairIndex.selectArea, EditorColorPairIndex.snippetTabStop,
    EditorColorPairIndex.highlightTrailingSpaces,
    EditorColorPairIndex.highlightFullWidthSpace, EditorColorPairIndex.scrollBarThumb,
    EditorColorPairIndex.scrollBarTrack, EditorColorPairIndex.whitespace,
    EditorColorPairIndex.diffViewerAddedWord,
    EditorColorPairIndex.diffViewerDeletedWord,
    EditorColorPairIndex.diffViewerAddedLineBg,
    EditorColorPairIndex.diffViewerDeletedLineBg, EditorColorPairIndex.diffViewerFiller,
  } ## Entries that draw no text of their own, only backgrounds and blank cells.

type StatusLineModeColor* = enum
  ## Theme keys that color the status line of every mode. They are not entries
  ## of their own: each sets the per-mode entries a theme leaves out.
  slmLine = "statusLineMode"
  slmLabel = "statusLineModeLabel"
  slmInactive = "statusLineModeInactive"

const
  StatusLineModeEntries*: array[StatusLineModeColor, set[EditorColorPairIndex]] = block:
    var entries: array[StatusLineModeColor, set[EditorColorPairIndex]]
    for index in EditorColorPairIndex:
      for kind in StatusLineModeColor:
        let suffix = ($kind)["statusLine".len .. ^1]
        if ($index).startsWith("statusLine") and ($index).endsWith(suffix):
          entries[kind].incl index
    entries

  StatusLineModeDescriptions*: array[StatusLineModeColor, string] = [
    "Status line in every mode (active) whose own key does not set it",
    "Status line mode label in every mode whose own key does not set it",
    "Status line in every mode (inactive) whose own key does not set it",
  ]

proc toTomlColorKey*(index: EditorColorPairIndex): string =
  ## Convert EditorColorPairIndex to its TOML key in the theme file.
  ## Names generally match the enum, with three "Bg"-stripped exceptions
  ## whose enum identifiers predate the inline-table TOML format
  ## (`currentLineBg`, `currentColumnBg`, `configModePopupBg`), plus
  ## `lspString` which is keyed as `string` to avoid the enum-keyword clash.
  case index
  of EditorColorPairIndex.lspString:
    "string"
  of EditorColorPairIndex.currentLineBg:
    "currentLine"
  of EditorColorPairIndex.currentColumnBg:
    "currentColumn"
  of EditorColorPairIndex.configModePopupBg:
    "configModePopup"
  else:
    $index

proc isTermDefaultColor*(rgb: Rgb): bool {.inline.} =
  ## Check if this RGB represents the terminal default color
  rgb == TerminalDefaultRgb

proc hexToRgb*(s: string): Result[Rgb, string] =
  ## Parse a hex color string to RGB.
  ## Examples: "#000000", "ff0000"

  if not ((s.len == 6 and not s.startsWith('#')) or (s.len == 7 and s.startsWith('#'))):
    return Result[Rgb, string].err "Invalid hex color"

  let hexStr =
    if s.startsWith('#'):
      s[1 .. 6]
    else:
      s

  # `fromHex` alone also skips `_` and accepts a `0x`/`#` prefix.
  if not hexStr.allCharsInSet(HexDigits):
    return Result[Rgb, string].err "Invalid hex color"

  var rgb: Rgb
  try:
    rgb = Rgb(
      red: fromHex[int16](hexStr[0 .. 1]),
      green: fromHex[int16](hexStr[2 .. 3]),
      blue: fromHex[int16](hexStr[4 .. 5]),
    )
  except CatchableError as e:
    return Result[Rgb, string].err fmt"Failed to parse hex color: {e.msg}"

  return Result[Rgb, string].ok rgb

proc parseThemeColor*(s: string): Result[Rgb, string] =
  ## Parse a color string for theme files.
  ## Supports:
  ##   - "termDefault" for terminal default color
  ##   - "#RRGGBB" or "RRGGBB" hex color format
  ##
  ## Examples:
  ##   parseThemeColor("termDefault") -> TerminalDefaultRgb
  ##   parseThemeColor("#ff0000") -> Rgb(red: 255, green: 0, blue: 0)

  if s == "termDefault":
    return Result[Rgb, string].ok TerminalDefaultRgb

  return hexToRgb(s)

proc toHex*(rgb: Rgb, withPrefix: bool = true): Option[string] =
  ## Convert RGB to hex color string.
  ## Returns None for terminal default color.

  if rgb.isTermDefaultColor:
    return none(string)

  let
    r = rgb.red.uint64.toHex(2).toLowerAscii
    g = rgb.green.uint64.toHex(2).toLowerAscii
    b = rgb.blue.uint64.toHex(2).toLowerAscii

  if withPrefix:
    return some(fmt"#{r}{g}{b}")
  else:
    return some(fmt"{r}{g}{b}")

proc isHexColor*(s: string, withPrefix: bool = true): bool =
  ## Check if string is a valid hex color code.

  if (not withPrefix and s.len == 6) or (s.startsWith('#') and s.len == 7):
    let hexStr =
      if s.startsWith('#'):
        s[1 .. 6]
      else:
        s[0 .. 5]

    var r, g, b: int
    try:
      r = fromHex[int](hexStr[0 .. 1])
      g = fromHex[int](hexStr[2 .. 3])
      b = fromHex[int](hexStr[4 .. 5])
    except ValueError:
      return false

    return (r >= 0 and r <= 255) and (g >= 0 and g <= 255) and (b >= 0 and b <= 255)

  return false

proc rgb*(hex: string): Rgb =
  ## Helper to create RGB from hex string. Panics on invalid input.
  hexToRgb(hex).get

proc inverseColor*(color: Rgb): Rgb =
  ## Return the inverse (complementary) color.

  if color.isTermDefaultColor:
    return color

  result.red = abs(color.red - 255)
  result.green = abs(color.green - 255)
  result.blue = abs(color.blue - 255)

const CubeLevels = [0'i32, 95, 135, 175, 215, 255]
  ## Channel values of the xterm 6x6x6 color cube (indices 16-231).

proc toCubeLevel(v: int32): int32 =
  ## Index of the cube level nearest to `v`.
  if v < 48:
    0
  elif v < 114:
    1
  else:
    (v - 35) div 40

proc rgbTo256Color*(r, g, b: int16): uint8 =
  ## Nearest index of the cube (16-231) or the gray ramp (232-255), as tmux's
  ## colour_find_rgb. 0-15 are left out: terminals draw them differently.
  let
    (r, g, b) = (clamp(r.int32, 0, 255), clamp(g.int32, 0, 255), clamp(b.int32, 0, 255))
    (ri, gi, bi) = (r.toCubeLevel, g.toCubeLevel, b.toCubeLevel)
    (cr, cg, cb) = (CubeLevels[ri], CubeLevels[gi], CubeLevels[bi])
    cubeIndex = uint8(16 + 36 * ri + 6 * gi + bi)
  if cr == r and cg == g and cb == b:
    return cubeIndex

  let
    grayIndex = clamp(((r + g + b) div 3 - 3) div 10, 0, 23)
    gray = 8 + 10 * grayIndex
    grayDist =
      (gray - r) * (gray - r) + (gray - g) * (gray - g) + (gray - b) * (gray - b)
    cubeDist = (cr - r) * (cr - r) + (cg - g) * (cg - g) + (cb - b) * (cb - b)

  if grayDist < cubeDist:
    uint8(232 + grayIndex)
  else:
    cubeIndex

proc xterm256ToRgb(index: uint8): Rgb =
  ## The RGB of an xterm palette entry in 16..255, which hosts rarely change.
  if index >= 232:
    let level = int16(8 + 10 * (index.int - 232))
    return Rgb(red: level, green: level, blue: level)
  proc level(i: int): int16 =
    if i == 0:
      0'i16
    else:
      int16(55 + 40 * i)

  let i = index.int - 16
  Rgb(red: level(i div 36), green: level((i div 6) mod 6), blue: level(i mod 6))

proc drawnRgb*(rgb: Rgb): Option[Rgb] =
  ## The RGB `toColorValue` puts on screen, when known: in 8/16 color modes
  ## the host's palette decides it, and the host's default is the host's.
  if rgb.isTermDefaultColor:
    return none(Rgb)
  case globalColorMode
  of cmk24bit:
    some(rgb)
  of cmk256color:
    some(xterm256ToRgb(rgbTo256Color(rgb.red, rgb.green, rgb.blue)))
  of cmkNone, cmk8color, cmk16color:
    none(Rgb)

proc toColorValue*(rgb: Rgb): ColorValue =
  ## Convert Rgb to celina ColorValue, respecting globalColorMode.

  if rgb.isTermDefaultColor:
    return ColorValue(kind: Default)

  case globalColorMode
  of cmkNone:
    # No colors - use terminal default
    return ColorValue(kind: Default)
  of cmk8color:
    # Convert to 8 basic ANSI colors
    let index = rgbTo8Color(rgb.red, rgb.green, rgb.blue)
    return ColorValue(kind: Indexed256, indexed256: index)
  of cmk16color:
    # Convert to 16 ANSI colors (includes bright variants)
    let index = rgbTo16Color(rgb.red, rgb.green, rgb.blue)
    return ColorValue(kind: Indexed256, indexed256: index)
  of cmk256color:
    # Convert to 256-color palette
    let index = rgbTo256Color(rgb.red, rgb.green, rgb.blue)
    return ColorValue(kind: Indexed256, indexed256: index)
  of cmk24bit:
    # True color RGB
    return ColorValue(
      kind: ColorKind.Rgb,
      rgb: RgbColor(r: rgb.red.uint8, g: rgb.green.uint8, b: rgb.blue.uint8),
    )

proc styleModifiers*(colorPair: ColorPair): set[StyleModifier] =
  ## The text attributes the pair itself sets.
  if colorPair.italic:
    result.incl StyleModifier.Italic
  if colorPair.bold:
    result.incl StyleModifier.Bold

proc toStyle*(colorPair: ColorPair): Style =
  ## Convert ColorPair to celina Style.
  result = Style(
    fg: colorPair.foreground.rgb.toColorValue,
    bg: colorPair.background.rgb.toColorValue,
    modifiers: colorPair.styleModifiers,
  )

proc toStyle*(colorPair: ColorPair, modifiers: set[StyleModifier]): Style =
  ## Convert ColorPair to celina Style with modifiers, plus the pair's own.
  result = Style(
    fg: colorPair.foreground.rgb.toColorValue,
    bg: colorPair.background.rgb.toColorValue,
    modifiers: modifiers + colorPair.styleModifiers,
  )

# The theme in use, as saved and edited (will be initialized from theme.nim).
# Draw with `getThemeColor` and `getThemeStyle`, as another may stand in for it.
var themeColors*: ThemeColors

type ThemeStandIn* = object ## Colors to draw in for the theme `theme`, edited or not.
  theme*, drawn*: ThemeColors

var
  themeStandIn: Option[ThemeStandIn]
  adjustedColors: ThemeColors
    # What is drawn for the theme while `drawsAdjusted`: a stand-in's colors, or
    # its own made to show in few colors
  drawsAdjusted: bool

proc getThemeColor*(index: EditorColorPairIndex): ColorPair {.inline.} =
  ## Get the color pair drawn for the current theme.
  if drawsAdjusted:
    adjustedColors[index]
  else:
    themeColors[index]

proc drawnThemeColors*(): ThemeColors =
  ## The colors drawn for the current theme.
  if drawsAdjusted: adjustedColors else: themeColors

proc getThemeStyle*(index: EditorColorPairIndex): Style {.inline.} =
  ## Get celina Style from current theme.
  index.getThemeColor.toStyle

proc getThemeStyle*(
    index: EditorColorPairIndex, modifiers: set[StyleModifier]
): Style {.inline.} =
  ## Get celina Style from current theme with modifiers.
  index.getThemeColor.toStyle(modifiers)

var
  themeGenerationCounter = 1
  drawnColorsGenerationCounter = 1

proc themeGeneration*(): int =
  ## Bumped on every theme change, but not when only the colors drawn for the
  ## theme do.
  themeGenerationCounter

proc drawnColorsGeneration*(): int =
  ## Bumped whenever the colors drawn change, so caches holding concrete colors
  ## can tell whether they are stale.
  drawnColorsGenerationCounter

proc isVersionOf(colors, theme: ThemeColors): bool =
  ## Whether `colors` is `theme` with some colors edited: most are still its.
  var same = 0
  for index in EditorColorPairIndex:
    same += ord(colors[index].foreground == theme[index].foreground)
    same += ord(colors[index].background == theme[index].background)
  same > colors.len

proc hidesText(pair: ColorPair): bool =
  ## Whether the text of `pair` is drawn in the color of its background. The
  ## terminal's default foreground and background are different colors.
  not pair.foreground.rgb.isTermDefaultColor and
    pair.foreground.rgb.toColorValue == pair.background.rgb.toColorValue

type AnsiPalette = array[16, int]

const
  DarkAnsi: AnsiPalette = [
    0x000000, 0x800000, 0x008000, 0x808000, 0x000080, 0x800080, 0x008080, 0xc0c0c0,
    0x808080, 0xff0000, 0x00ff00, 0xffff00, 0x0000ff, 0xff00ff, 0x00ffff, 0xffffff,
  ] ## The palette of the 256-color table.
  XtermAnsi: AnsiPalette = [
    0x000000, 0xcd0000, 0x00cd00, 0xcdcd00, 0x0000ee, 0xcd00cd, 0x00cdcd, 0xe5e5e5,
    0x7f7f7f, 0xff0000, 0x00ff00, 0xffff00, 0x5c5cff, 0xff00ff, 0x00ffff, 0xffffff,
  ] ## The palette xterm draws by default, with brighter colors.

proc approxRgb(value: ColorValue, ansi = DarkAnsi): Rgb =
  ## The RGB of a color other than the default, with `ansi` for the first 16.
  if value.kind == ColorKind.Rgb:
    return
      Rgb(red: value.rgb.r.int16, green: value.rgb.g.int16, blue: value.rgb.b.int16)
  let index = value.indexed256
  if index >= 16:
    return xterm256ToRgb(index)
  let hex = ansi[index]
  Rgb(
    red: int16(hex shr 16),
    green: int16((hex shr 8) and 0xff),
    blue: int16(hex and 0xff),
  )

proc luminance(color: Rgb): float =
  ## As WCAG defines it.
  proc linear(channel: int16): float =
    let c = channel.float / 255
    if c <= 0.03928:
      c / 12.92
    else:
      pow((c + 0.055) / 1.055, 2.4)

  0.2126 * color.red.linear + 0.7152 * color.green.linear + 0.0722 * color.blue.linear

proc contrast*(a, b: Rgb): float =
  ## The contrast ratio of two colors as WCAG defines it, 1 to 21.
  let (x, y) = (a.luminance, b.luminance)
  (max(x, y) + 0.05) / (min(x, y) + 0.05)

const MinContrast = 2.0

proc isReadable(fg, bg: ColorValue, minContrast = MinContrast, ansi = DarkAnsi): bool =
  ## Whether text in `fg` stands out from `bg`, on a host drawing `ansi`. A
  ## default color, which only the host knows, is assumed to.
  if fg.kind == Default or bg.kind == Default:
    return true
  contrast(fg.approxRgb(ansi), bg.approxRgb(ansi)) >= minContrast

proc isReadable(pair: ColorPair): bool =
  ## Whether the text of `pair` stands out from its background as drawn.
  isReadable(pair.foreground.rgb.toColorValue, pair.background.rgb.toColorValue)

proc canBeReadable(fg, bg: ColorValue): bool =
  ## Whether `isReadable` in either palette. Hosts differ in how bright the first
  ## colors are, and a theme's color is only given up if hard to read in both.
  isReadable(fg, bg, ansi = DarkAnsi) or isReadable(fg, bg, ansi = XtermAnsi)

proc canBeReadable(pair: ColorPair): bool =
  canBeReadable(pair.foreground.rgb.toColorValue, pair.background.rgb.toColorValue)

proc isSurelyReadable*(fg, bg: ColorValue, minContrast = MinContrast): bool =
  ## Whether `isReadable` in both palettes, as a color the theme did not pair
  ## with `bg` must be.
  isReadable(fg, bg, minContrast, DarkAnsi) and
    isReadable(fg, bg, minContrast, XtermAnsi)

const AnsiColors = [
  # Colors that 16 colors draw as each index, and 8 colors as the one of its hue.
  "#000000", "#800000", "#008000", "#808000", "#000080", "#800080", "#008080",
  "#a0a0a0", "#606060", "#ff0000", "#00ff00", "#ffff00", "#0000ff", "#ff00ff",
  "#00ffff", "#ffffff",
].mapIt(ThemeColor(rgb: rgb(it)))

proc drawsFewColors*(): bool {.inline.} =
  ## Whether colors are drawn in 8 or 16, where different ones can be the same.
  globalColorMode in {cmk8color, cmk16color}

type TintGroup =
  tuple[surface: EditorColorPairIndex, alsoOn, tints, beside: set[EditorColorPairIndex]]
  ## Entries, `tints`, that mark a part of `surface` by their background, which
  ## must show. Not those meant to be faint, as the cursor line. They must also
  ## show on `alsoOn`, and are kept apart from `beside`, entries of other groups
  ## drawn on them, if possible.

func tintGroup(
    surface: EditorColorPairIndex,
    tints: set[EditorColorPairIndex],
    alsoOn: set[EditorColorPairIndex] = {},
    beside: set[EditorColorPairIndex] = {},
): TintGroup =
  (surface: surface, alsoOn: alsoOn, tints: tints, beside: beside)

const
  TextTints = {
    EditorColorPairIndex.selectArea, EditorColorPairIndex.snippetTabStop,
    EditorColorPairIndex.yankHighlight, EditorColorPairIndex.searchResult,
    EditorColorPairIndex.findCharMatch, EditorColorPairIndex.replaceText,
    EditorColorPairIndex.parenPair, EditorColorPairIndex.currentWord,
  } ## The highlights of the editor's text. `shownOver` draws them over a line.

  TintGroups = [
    # `TextTints` first: the rows below are kept apart from what it draws.
    tintGroup(surface = EditorColorPairIndex.default, tints = TextTints),
    tintGroup(
      surface = EditorColorPairIndex.default,
      tints = {
        EditorColorPairIndex.currentFile, EditorColorPairIndex.viewerSelectedLine,
        EditorColorPairIndex.backupManagerCurrentLine,
        EditorColorPairIndex.recoveryManagerCurrentLine,
        EditorColorPairIndex.configModeCurrentLine,
      },
      beside = {EditorColorPairIndex.searchResult},
    ),
    tintGroup(
      surface = EditorColorPairIndex.popupWindow,
      tints = {
        EditorColorPairIndex.popupWinCurrentLine,
        EditorColorPairIndex.popupWindowMatchSel,
      },
    ),
    tintGroup(
      surface = EditorColorPairIndex.picker,
      tints =
        {EditorColorPairIndex.pickerSelection, EditorColorPairIndex.pickerMatchSel},
    ),
    tintGroup(
      surface = EditorColorPairIndex.pickerPreview,
      # The preview takes cells on the editor's background for its surface.
      alsoOn = {EditorColorPairIndex.default},
      tints = {
        EditorColorPairIndex.pickerPreviewLine, EditorColorPairIndex.pickerPreviewMatch
      },
    ),
    tintGroup(
      surface = EditorColorPairIndex.configModePopupBg,
      tints = {EditorColorPairIndex.configModePopupSelected},
    ),
  ]

proc hueBits(color: Rgb): int =
  ## The ANSI color, 1 to 6, of the hue of `color` however pale or dark it is,
  ## or 0 if it is nearly grey.
  let
    channels = [color.red.int, color.green.int, color.blue.int]
    low = min(channels)
    spread = max(channels) - low
  if spread < 8:
    return 0
  for i, channel in channels:
    if (channel - low) * 2 >= spread:
      result = result or (1 shl i)

proc isGreyish(color: Rgb): bool =
  ## Whether `color` reads as grey, though `hueBits` may give it a hue.
  let
    high = max([color.red, color.green, color.blue]).int
    low = min([color.red, color.green, color.blue]).int
  (high - low) * 10 < high * 3

proc readableShade(
    hue: int, bg: ColorValue, canDependOnHost = false
): Option[ThemeColor] =
  ## The dark or light color of `hue` that is readable on `bg`, if one is. With
  ## `canDependOnHost`, one readable in either palette will do if none is in both.
  let shades =
    if hue == 0:
      [AnsiColors[8], AnsiColors[0]] # Grey first, apart from black text
    else:
      [AnsiColors[hue], AnsiColors[hue + 8]]
  for shade in shades:
    if isSurelyReadable(shade.rgb.toColorValue, bg):
      return some(shade)
  if canDependOnHost:
    for shade in shades:
      if canBeReadable(shade.rgb.toColorValue, bg):
        return some(shade)

proc blackOrWhite(bg: ColorValue): ThemeColor =
  ## The one that stands out more from `bg`, in the palette where it does less.
  let (black, white) = (AnsiColors[0], AnsiColors[15])
  if bg.kind == Default:
    return black

  proc worstContrast(color: ThemeColor): float =
    let fg = color.rgb.toColorValue
    min(
      contrast(fg.approxRgb(DarkAnsi), bg.approxRgb(DarkAnsi)),
      contrast(fg.approxRgb(XtermAnsi), bg.approxRgb(XtermAnsi)),
    )

  if black.worstContrast >= white.worstContrast: black else: white

proc hidesText*(index: EditorColorPairIndex): bool =
  ## Whether the theme itself gives the text of `index` the color of its
  ## background. Colors that are the same only as drawn do not count.
  let (fg, bg) = (themeColors[index].foreground, themeColors[index].background)
  fg == bg and not fg.rgb.isTermDefaultColor

proc onBg(style: Style, bg, fallback: ColorValue, hidden: bool): Style =
  result = style
  result.bg = bg
  if not drawsFewColors() or style.bg == bg:
    return
  if hidden:
    # As a foreground, the default is the terminal's text color.
    if bg.kind != Default:
      result.fg = bg
    return
  if isSurelyReadable(style.fg, bg):
    return
  let
    hue = style.fg.approxRgb.hueBits
    shade =
      if hue == 0:
        none(ThemeColor)
      else:
        readableShade(hue, bg)
  result.fg =
    if shade.isSome:
      shade.get.rgb.toColorValue
    elif fallback.kind == Indexed256 and isSurelyReadable(fallback, bg):
      fallback
    else:
      bg.blackOrWhite.rgb.toColorValue

proc onBg*(style: Style, bg: ColorValue, hidden = false): Style =
  ## `style` on the background `bg` instead of its own. In 8 and 16 colors, text
  ## that would be hard to read there takes another shade, the editor's text
  ## color, or black or white, and `hidden` text the color of `bg`.
  ## Put text on a background with this, not by setting `bg`, and only once, on
  ## the background it ends up on: a second time starts from the changed color.
  if not drawsFewColors():
    # Every text cell comes here: do not look up a color that goes unused.
    result = style
    result.bg = bg
    return
  style.onBg(bg, getThemeStyle(EditorColorPairIndex.default).fg, hidden)

proc onTint*(style, tint: Style, hidden = false): Style =
  ## `onBg` for the background of `tint`, with its text color for the editor's.
  style.onBg(tint.bg, tint.fg, hidden)

proc onTint*(index: EditorColorPairIndex, tint: Style): Style =
  ## The style of `index` on the background of `tint`, hidden if the theme
  ## hides it.
  index.getThemeStyle.onTint(tint, index.hidesText)

proc readableOnTint*(
    index: EditorColorPairIndex,
    tint: Style,
    minContrast = MinContrast,
    standIns: openArray[EditorColorPairIndex] = [],
    showsHidden = false,
): Style =
  ## `onTint`, kept readable in every color mode: text below `minContrast` takes
  ## the color of one of `standIns`, the tint's or the editor's text color, or
  ## black or white. Text the theme hides stays hidden, unless `showsHidden`.
  ## Not for syntax colors, which are the theme's to choose.
  let hidden = index.hidesText and not showsHidden
  result = index.getThemeStyle.onTint(tint, hidden)
  if hidden:
    if tint.bg.kind != Default:
      result.fg = tint.bg
    return

  proc shows(candidate: EditorColorPairIndex): bool =
    # A hidden color may not show on the terminal's own, unknown background.
    not (tint.bg.kind == Default and candidate.hidesText) and
      isSurelyReadable(candidate.getThemeStyle.fg, tint.bg, minContrast)

  if index.shows:
    result.fg = index.getThemeStyle.fg
    return
  for standIn in standIns:
    if standIn.shows:
      result.fg = standIn.getThemeStyle.fg
      return
  # In few colors, `onTint` may have found a readable shade of its own color.
  let mustChange = index.hidesText and (tint.bg.kind == Default or result.fg == tint.bg)
  if drawsFewColors() and not mustChange and
      isSurelyReadable(result.fg, tint.bg, minContrast):
    return
  for fg in [tint.fg, getThemeStyle(EditorColorPairIndex.default).fg]:
    if isSurelyReadable(fg, tint.bg, minContrast):
      result.fg = fg
      return
  result.fg = tint.bg.blackOrWhite.rgb.toColorValue

const MinGuideContrast = 1.8 # Guides are faint on purpose.

proc guideOnTint*(tint: Style): Style =
  ## The style of an indentation guide on `tint`.
  EditorColorPairIndex.indentationLine.readableOnTint(
    tint, MinGuideContrast, [EditorColorPairIndex.whitespace]
  )

proc cutMarkOnTint*(tint: Style): Style =
  ## The style on `tint` of the `<` or `>` for a character cut by an edge: that
  ## of a guide, but shown even if the theme hides guides, as it stands for text.
  const Guide = EditorColorPairIndex.indentationLine
  if tint.bg in [Guide.getThemeStyle.bg, getThemeStyle(EditorColorPairIndex.default).bg] and
      not Guide.hidesText:
    # The theme chose how faint a guide is here.
    result = Guide.onTint(tint)
    if result.fg != tint.bg:
      return
  result = Guide.readableOnTint(
    tint, MinGuideContrast, [EditorColorPairIndex.whitespace], showsHidden = true
  )

proc tintColors(hue: int, isLight: bool): seq[ThemeColor] =
  ## Colors for a background that must show on a light or dark surface, the one
  ## of `hue` first.
  let others =
    if isLight:
      @[6, 3, 2, 5, 4, 1]
    else:
      @[4, 5, 6, 2, 3, 1]
  for hue in @[hue] & others:
    result.add AnsiColors[
      if hue == 0:
        8
      elif isLight:
        hue + 8
      else:
        hue
    ]

proc standsApart(a, b: ColorValue): bool =
  ## Whether backgrounds `a` and `b` are told apart at a glance: by their hue, or
  ## as shades of one hue by enough contrast in both palettes.
  a.kind != Indexed256 or b.kind != Indexed256 or
    a.approxRgb.hueBits != b.approxRgb.hueBits or isSurelyReadable(a, b)

proc pickTint(
    hue: int, isLight: bool, avoided, taken: openArray[ColorValue]
): Option[ThemeColor] =
  ## The first of `tintColors` drawn as none of `avoided`. One that stands apart
  ## from all of those comes first, then one drawn as none of `taken`.
  var best = -1
  for color in tintColors(hue, isLight):
    let drawn = color.rgb.toColorValue
    if drawn in avoided:
      continue
    let rank = 2 * ord(avoided.allIt(drawn.standsApart(it))) + ord(drawn notin taken)
    if rank > best:
      best = rank
      result = some(color)

proc isLight(surface: ColorValue): bool =
  surface.kind == Indexed256 and surface.approxRgb.luminance > 0.18

proc shownOver*(tint: Style, under: ColorValue): Style =
  ## `tint`, a highlight of the editor's text, drawn over a line whose own
  ## background is `under`. In 8 and 16 colors, one of the same color takes
  ## another, if there is one that no other highlight has. Draw a highlight
  ## over a line that may have a background with this.
  if not drawsFewColors() or tint.bg != under or under.kind != Indexed256:
    return tint
  let editorBg = getThemeStyle(EditorColorPairIndex.default).bg
  if tint.bg == editorBg:
    return tint # The theme marks it by its text only
  var taken: seq[ColorValue]
  for index in TextTints:
    taken.add getThemeStyle(index).bg
  let color =
    pickTint(under.approxRgb.hueBits, editorBg.isLight, [under, editorBg], taken)
  if color.isSome:
    tint.onBg(color.get.rgb.toColorValue)
  else:
    tint

proc withTintsShown(colors: ThemeColors): ThemeColors =
  ## `colors` with the backgrounds in `TintGroups` that are drawn as the surface
  ## they are on, though they differ from it, in a color that shows.
  result = colors
  for group in TintGroups:
    let ground = colors[group.surface].background.rgb.toColorValue
    if ground.kind != Indexed256:
      continue
    var avoided: seq[ColorValue]
    for surface in group.alsoOn + {group.surface}:
      avoided.add colors[surface].background.rgb.toColorValue
    for index in group.tints:
      let
        bg = colors[index].background
        drawn = bg.rgb.toColorValue
      var isLost = false
      for surface in group.alsoOn + {group.surface}:
        let own = colors[surface].background
        isLost = isLost or (bg != own and drawn == own.rgb.toColorValue)
      if not isLost or bg == colors[group.surface].background:
        continue
      var taken: seq[ColorValue]
      for other in group.tints + group.beside:
        if colors[other].background != bg:
          taken.add result[other].background.rgb.toColorValue
      let color = pickTint(bg.rgb.hueBits, ground.isLight, avoided, taken)
      if color.isSome:
        result[index].background = color.get

proc withTextReadable(colors, theme: ThemeColors): ThemeColors =
  ## `colors`, those of `theme` with some backgrounds changed, with text that is
  ## hard to read as drawn in a readable color of its hue, or else black or
  ## white. Text the theme hides stays hidden, and indentation guides faint.
  result = colors
  for index in EditorColorPairIndex:
    let (fg, bg) = (theme[index].foreground, colors[index].background)
    if fg == theme[index].background:
      result[index].foreground = bg
      continue
    if index in NoTextEntries or index == EditorColorPairIndex.indentationLine:
      continue
    let
      drawn = bg.rgb.toColorValue
      # Grey has no hue worth a color that some hosts draw unreadable.
      canDependOnHost = bg == theme[index].background and not fg.rgb.isGreyish
      isKept =
        if canDependOnHost:
          colors[index].canBeReadable
        else:
          isSurelyReadable(fg.rgb.toColorValue, drawn)
    if not isKept:
      let shade = readableShade(fg.rgb.hueBits, drawn, canDependOnHost)
      result[index].foreground = if shade.isSome: shade.get else: drawn.blackOrWhite

proc withEditsFrom(standIn: ThemeStandIn, colors: ThemeColors): ThemeColors =
  ## What `standIn` draws, with what `colors` changed of its theme kept. Where
  ## one side changed would be hard to read, the other is that of `colors` too
  ## if that is readable. Text still hidden gets any other side that shows it,
  ## but text `colors` itself hides stays hidden. A background that stands out
  ## from the editor's never stops doing so for a foreground edited: the text
  ## turns black or white instead.
  result = standIn.drawn

  proc drawsAsEditor(colors: ThemeColors, bg: ThemeColor): bool =
    bg.rgb.toColorValue ==
      colors[EditorColorPairIndex.default].background.rgb.toColorValue

  for index in EditorColorPairIndex:
    let
      (own, base) = (colors[index], standIn.theme[index])
      fgEdited = own.foreground != base.foreground
      bgEdited = own.background != base.background
    if fgEdited:
      result[index].foreground = own.foreground
    if bgEdited:
      result[index].background = own.background
    if index in NoTextEntries and not bgEdited:
      discard # No text to keep readable
    elif (fgEdited or bgEdited) and own.foreground == own.background and
        not own.foreground.rgb.isTermDefaultColor:
      if bgEdited:
        result[index].foreground = own.background
      else:
        result[index].foreground = result[index].background
    elif fgEdited and not bgEdited and not result[index].isReadable and
        (own.isReadable or result[index].hidesText) and
        not result.drawsAsEditor(result[index].background) and
        result.drawsAsEditor(own.background):
      result[index].foreground = result[index].background.rgb.toColorValue.blackOrWhite
    elif fgEdited != bgEdited and not result[index].isReadable and own.isReadable:
      result[index].foreground = own.foreground
      result[index].background = own.background
    elif fgEdited != bgEdited and result[index].hidesText:
      for other in [
        if fgEdited: own.background else: own.foreground,
        ThemeColor(rgb: rgb("#000000")),
        ThemeColor(rgb: rgb("#ffffff")),
      ]:
        if fgEdited:
          result[index].background = other
        else:
          result[index].foreground = other
        if not result[index].hidesText:
          break
    if own.italic != base.italic:
      result[index].italic = own.italic
    if own.bold != base.bold:
      result[index].bold = own.bold

proc updateDrawnColors() =
  drawsAdjusted =
    themeStandIn.isSome and themeColors.isVersionOf(themeStandIn.get.theme)
  if drawsAdjusted:
    adjustedColors = themeStandIn.get.withEditsFrom(themeColors)
  elif drawsFewColors():
    drawsAdjusted = true
    adjustedColors = themeColors.withTintsShown.withTextReadable(themeColors)
  inc drawnColorsGenerationCounter

proc setThemeColors*(colors: ThemeColors) =
  ## Set the current theme colors.
  themeColors = colors
  inc themeGenerationCounter
  updateDrawnColors()

proc setColorMode*(mode: ColorModeKind, standIn = none(ThemeStandIn)) =
  ## Draw in `mode`, and in `standIn` for the theme it names.
  if mode != globalColorMode or standIn != themeStandIn:
    globalColorMode = mode
    themeStandIn = standIn
    updateDrawnColors()

when not defined(moe.embedded):
  var cachedTerminalCapability: Option[ColorModeKind] = none(ColorModeKind)

  proc toColorModeKind(support: ColorSupport): ColorModeKind =
    case support
    # Not cmkNone: the selection, search matches and status line are only
    # visible by color. An explicit `colorMode = "none"` still turns it off.
    of NoColor, Color8:
      cmk8color
    of Color16:
      cmk16color
    of Color256:
      cmk256color
    of TrueColor:
      cmk24bit

  proc detectTerminalColorCapability*(): ColorModeKind =
    ## The colors the terminal supports, as celina detects them from the
    ## environment and terminfo. Cached after the first call.
    if cachedTerminalCapability.isNone:
      var env = currentColorSupportEnv()
      # NO_COLOR is not supported: it would override an explicit colorMode too.
      env.noColor = ""
      cachedTerminalCapability = some(detectColorSupport(env).toColorModeKind)
    cachedTerminalCapability.get

  proc colorModeRank(mode: ColorModeKind): int {.inline.} =
    ## Return rank of color mode (higher = more colors)
    case mode
    of cmk8color: 0
    of cmk16color: 1
    of cmk256color: 2
    of cmk24bit: 3
    of cmkNone: -1
      # Special case

proc applyColorModeFallback*(requested: ColorModeKind): ColorModeKind =
  ## Apply fallback if the requested color mode exceeds terminal capability.
  ## Returns the requested mode if supported, otherwise falls back to
  ## the highest supported mode.

  if requested == cmkNone:
    return cmkNone

  when defined(moe.embedded):
    # Embedded frontends render color values themselves and have no terminal
    # capability to probe. Honor the host's requested color precision.
    return requested
  else:
    let capability = detectTerminalColorCapability()

    if colorModeRank(requested) <= colorModeRank(capability):
      return requested
    else:
      return capability
