type: Fixed

**Wayland screen capture resilience under load and after idle.** `gt:capture` now destroys temporary cursor sessions right after reading the pointer so idle capture sockets no longer overflow, fails fast on hung-up sockets, revives and retries once when a capture or query discovers a broken connection, and uses wider timeouts on loaded systems.
