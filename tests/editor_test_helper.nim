## Shared test helpers for handler-dispatch tests.

import ../src/moepkg/buffer
import ../src/moepkg/types
import ../src/moepkg/window_manager
import ../src/moepkg/key_bindings
import ../src/moepkg/key_router
from ../src/moepkg/types/editor_types import Editor
from ../src/moepkg/command_handlers/handler_types import HandlerManager

proc createTestEditor*(
    buf: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    keyBindingRegistry: KeyBindingRegistry = nil,
    handlerManager: HandlerManager = nil,
): Editor =
  ## Wrap the supplied buffer/state/viewport into a minimal Editor with a
  ## single active window so handler dispatch tests can run against the
  ## Editor-based API.
  ##
  ## `keyBindingRegistry` defaults to a fresh empty registry. Tests that
  ## exercise runtime mappings should pass the manager's own registry here so
  ## the embedded `KeyRouter` sees the same mapping table.
  ##
  ## `handlerManager` is stored on `Editor.handlerManager` so the replay
  ## paths (`runKey`, the typeahead) can dispatch through it.
  state.activeWindow.setTab(buf)
  state.activeWindow.viewport = viewport
  let registry =
    if keyBindingRegistry.isNil:
      newKeyBindingRegistry()
    else:
      keyBindingRegistry
  let page = EditorWindowManager(windows: @[state.activeWindow], activeWindowIndex: 0)
  Editor(
    state: state,
    tabPages: @[page],
    currentTabPage: page,
    keyBindingRegistry: registry,
    keyRouter: newKeyRouter(registry, TimeoutPolicy(timeoutlen: 1000, enabled: true)),
    handlerManager: handlerManager,
  )
