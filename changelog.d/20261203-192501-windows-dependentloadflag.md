type: Security

**`toolbox`: Windows builds link with `/DEPENDENTLOADFLAG:0x800`**: `linker_flag` adds `WINDOWS_LOAD_SYSTEM32` (`/DEPENDENTLOADFLAG:0x800`) to every Windows `build` (and `tk` adds it to shipped Windows demos and apps), so Windows loads statically imported DLLs from System32 only and never from a download folder before `base.dll_search_restrict` runs. Windows `test` builds omit it so tests beside WARP's `d3d10warp.dll` keep loading it.
