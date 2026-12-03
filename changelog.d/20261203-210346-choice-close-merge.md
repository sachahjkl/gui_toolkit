type: Fixed

**`ui.choice_memory_close` keeps a choice made before the file was read, however busy the chores are**: the writer reads the file on its own thread just before its write and merges it. The close waited 2 s for a read on the shared chores, and a choice was lost when they were held.
