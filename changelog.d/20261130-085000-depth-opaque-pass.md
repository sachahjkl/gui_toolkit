type: Changed

**Opaque shapes hide what is under them on the GPU.** A window draws its opaque plain shapes front to back with a depth test before the rest, so covered pixels are skipped and the picture stays the same. Its first frames draw without the pass until the pre-warming thread has made its pipelines: no frame waits for a compile. A window drawn by WebGPU on Windows has no depth pass: there, Direct3D 12 compiled each pipeline for seconds and held the device meanwhile. An offscreen renderer uses it only when asked (`render.set_depth_pass`).
