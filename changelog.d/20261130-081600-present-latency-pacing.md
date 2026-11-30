type: Fixed

**Input-to-screen latency and Wayland input pacing**: `render.pace_frame` now waits via `wait_frame_slot` so Windows waits pump and timestamp input and WebGPU avoids acquiring a swap chain image before the JIT sleep; `gt:host` now paces continuous input on Wayland Mailbox surfaces instead of bypassing `host_pace`, and feeds `Event.stamp`, frame-read time and continuous-run state so `render.latency_summary` and missed-refresh counters report real numbers.
