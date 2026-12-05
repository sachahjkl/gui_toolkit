# Trame Guides

Trame is an immediate-mode GUI toolkit for native desktop applications written in Formula. Applications run on Win32 with Direct3D 12 on Windows, and on X11 or Wayland with Vulkan on Linux.

## Start here

- [Getting started](getting-started.md): add Trame as a submodule, open a window with `host.Host`, configure build flags, and follow threading rules.
- [Build options and binary size](builds.md): inspect compile-time `--define` flags and dead-code elimination.
- [Agent skills](skills.md): connect coding agents to Trame rules and documentation references.

## Core guides

| Area | Start with |
|---|---|
| Interface and layout | [Widgets](widgets.md), [Themes and finishes](themes.md), [Views and dialogs](views.md), [Docking](docking.md), [Data views](data-views.md) |
| Live designer and history | [Live `@(...)` GUI designer](designer.md), [Undo stacks and branching trees](undo.md), [Flowgraph](flowgraph.md) |
| Rendering and text | [Rendering backends](rendering.md), [2D drawing](draw.md), [Text layout](text.md), [Application shaders](shaders.md) |
| Desktop integration | [Platform backends](platform.md), [Desktop integration](desktop.md), [Settings page](prefs_page.md), [Updates](update.md) |
| Concurrency | [Background tasks](tasks.md), [Posting from workers](post.md), [Frame cadence](pacing.md) |
| Testing and tooling | [Testing interfaces](testing.md), [DevTools endpoint](devtools.md), [Project tools](toolbox.md), [Changelog fragments](changelog.md) |

## API Reference

For every public type, constant, and procedure across all `trame:*` modules, open the [API Reference](https://trame.froment.software/ref/) or press `/` inside the Reference section to search symbols directly.
