type: Fixed

**`ui.Open_With`**: a file of a type no application declares has a way to open. The applications of
`application/octet-stream` come last for every file, and "Choose an application…" always ends the list. On Linux
`ui.open_with_chooser` lists every application (`desktop.applications`) with a search and "Always use for this type"
(`desktop.set_default_handler`, the person's mimeapps.list); on Windows `desktop.open_with_dialog` shows the system's
dialog. A program builds `ui.open_with_chooser` each frame; the file picker and the file tree do.
