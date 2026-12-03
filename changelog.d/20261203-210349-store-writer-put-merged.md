type: Added

**`store.writer_put_merged(&w, data, merge, user)`**: the next write reads the file first, on the worker, and writes what `merge` makes of the file and the content put (`store.Merge_Proc`).
