type: Fixed

**Pictures no longer disappear after the graphics device is recovered**: the program's logo, a menu's icons, the setup's marks, the file picker's preview, the mark editor's picture and blurred copies, the thumbnails and the picture cache upload their pixels again (or ask for them again) when the device is new. `render.Kept_Texture` (`kept_texture`, `kept_release`) does it for a program's own texture whose pixels it keeps.
