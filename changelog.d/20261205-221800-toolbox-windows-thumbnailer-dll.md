type: Fixed

**Toolbox Windows thumbnailer DLL builds.** `toolbox.build_thumbnailer` now builds Windows thumbnailer DLLs with Formula (`formula build --emit-obj --target windows` + `lld-link /DLL /EXPORT:DllGetClassObject /EXPORT:DllCanUnloadNow`) instead of invoking `odin`.
