type: Fixed

**A refused drop on Wayland is no longer finished**: a drop that the window refused (no accepted type, or no action that the compositor chose) now reaches the program as `Drop_Leave`, without `wl_data_offer.finish`. Before, the window sent `finish` on every drop, before the program saw it: wayland.xml makes that the protocol error `invalid_finish`, which ends the connection. A drop that the program refuses at its `Drop` (with `drop_sync_set`) is no longer finished either. Each drag offer that names no window of the program is now destroyed at once.
