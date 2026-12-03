type: Fixed

**`dbus`: connection allocations stay on the connection's allocator**: `dbus.Conn` keeps the allocator passed to `connect_bus` and `connect_bus_address`, and uses it for `unique_name`, `waiters`, `reply_arenas`, subscriptions, exported objects, and `conn_close`. On Linux, `platform.session_bus` no longer leaks 4 blocks into the first `testkit/session` test's tracking allocator.
