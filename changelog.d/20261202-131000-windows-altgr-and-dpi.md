type: Fixed

**Windows AltGr, mixed-DPI moves, modal drag cleanup, and capture pacing**: AltGr on European keyboard layouts no longer reports `Ctrl+Alt` or steals typed symbols (`@`, `€`, `{`, `}`, `[`, `]`, `~`, `\`) as shortcuts while genuine `Ctrl+Alt` chords keep working; fullscreen `WM_DPICHANGED` and `move_to_active_monitor` scale cleanly across mixed-DPI monitors; `TIMER_MODAL_FRAME` is always disarmed on window destruction; active Windows capture streams scope `timeBeginPeriod(1)` / `timeEndPeriod(1)` so sub-16 ms frame pacing sleeps do not quantize to 15.6 ms.
