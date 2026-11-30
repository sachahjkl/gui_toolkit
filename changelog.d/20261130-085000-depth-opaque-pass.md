type: Changed

**Front-to-back opaque depth pass**: draw guaranteed-opaque plain quads front to back with a `Depth32Float` / `D32_FLOAT` depth test before translucent primitives back to front, skipping covered pixels while keeping exact painter's-order output.
