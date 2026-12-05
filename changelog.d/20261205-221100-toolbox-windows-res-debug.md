type: Fixed

**Toolbox Windows resources and Debug builds.** `toolbox.program_build` now compiles the generated Windows `.rc` script into a `.res` file (via `rc` or `llvm-rc`) and links it into the executable, and passes `DEBUG=true` in Debug mode so DevTools and debug checks activate automatically.
