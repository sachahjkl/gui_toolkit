type: Fixed

**Background clipboard copies on Wayland.** `platform.clipboard_set` and `clipboard_set_image` now publish through `ext_data_control_manager_v1` or `zwlr_data_control_manager_v1` when the compositor offers them, so copies made without keyboard focus (such as tray actions, OCR after hiding an overlay, or Copy right before closing a window) are no longer dropped by compositors that reject unfocused `wl_data_device.set_selection`.
