type: Changed

**Incremental instance buffer upload**: track the bytes last uploaded per instance page and write only changed instance ranges to the GPU on both WebGPU and Direct3D 11.
