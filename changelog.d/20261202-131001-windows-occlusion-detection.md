type: Added

**`platform.is_window_occluded` and `process.warm_defender`**: Windows now detects hidden, minimized, DWM-cloaked, and z-order-covered windows via `SetWinEventHook` and an exact opaque rectangle-union check so `gt:host` pauses animations while covered and wakes immediately when uncovered; `process.warm_defender` warms Windows Defender's image scan cache on newly installed or updated binaries off the interface thread (`CREATE_SUSPENDED | CREATE_NO_WINDOW`).
