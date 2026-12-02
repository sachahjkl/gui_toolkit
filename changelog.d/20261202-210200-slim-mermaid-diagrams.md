type: Changed

**Smaller Mermaid builds**: `gt_mermaid` now compiles only `merman`'s `svg` renderer and the 11 standard Mermaid diagram families (`flowchart`, `sequence`, `class`, `state`, `er`, `gantt`, `pie`, `mindmap`, `timeline`, `git-graph`, `xychart`) with `opt-level = "z"`, dropping the extra diagram families and Cytoscape/ELK layout engines to shrink `libgt_native.a` by ~15.8 MiB (-21%).
