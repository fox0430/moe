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

## The configured sizes of each popup window: its own settings and those of
## `[PopupWindow]`. `menuWidthLimits` and `menuRows` settle them for a screen.
## The picker and the notifications have only their own.

import types/[config_types, popup_size]

export popup_size

func limits(config: EditorConfig, own: PopupSizes): PopupLimits =
  let c = config.popupWindow
  PopupLimits(
    own: own,
    shared:
      PopupSizes(maxHeight: c.maxHeight, minWidth: c.minWidth, maxWidth: c.maxWidth),
  )

func windowSizes(c: AutocompleteConfig | LspPopupConfig): PopupSizes =
  PopupSizes(
    maxHeight: c.windowMaxHeight, minWidth: c.windowMinWidth, maxWidth: c.windowMaxWidth
  )

func completionLimits*(config: EditorConfig): PopupLimits =
  config.limits(config.autocomplete.windowSizes)

func docPanelLimits*(config: EditorConfig): PopupLimits =
  let c = config.autocomplete
  config.limits(
    PopupSizes(
      maxHeight: c.docWindowMaxHeight,
      minWidth: c.docWindowMinWidth,
      maxWidth: c.docWindowMaxWidth,
    )
  )

func hoverLimits*(config: EditorConfig): PopupLimits =
  config.limits(config.lsp.hover.windowSizes)

func codeLensLimits*(config: EditorConfig): PopupLimits =
  config.limits(config.lsp.codeLens.windowSizes)

func signatureHelpLimits*(config: EditorConfig): PopupLimits =
  let c = config.lsp.signatureHelp
  config.limits(PopupSizes(minWidth: c.windowMinWidth, maxWidth: c.windowMaxWidth))

func configMenuLimits*(config: EditorConfig): PopupLimits =
  config.limits(PopupSizes())
