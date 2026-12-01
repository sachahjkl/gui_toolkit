type: Fixed

**`ui.Open_With`**: a file of a type no application declares has a way to open. The applications of
`application/octet-stream` come last for every file, and "Choose an application…" always ends the list. On Linux
the chooser lists every application (`desktop.applications`) with a search and "Always use for this type"
(`desktop.set_default_handler`, the person's mimeapps.list); on Windows `desktop.open_with_dialog` shows the system's
dialog. The State builds the chooser at the end of its build: a program calls nothing more. The application chosen
opens the file (`open_with_run`), or goes to the program's `on_chosen`.
