type: Fixed

**`render.Kept_Texture`, `ui.Open_With`, `ui.Thumb_Cache`, `ui.logo`, and `setup.logo_make`**: releasing or switching
a `Kept_Texture` after its renderer is freed no longer reads freed memory, and dimension or renderer changes recreate
the texture; `ui.Open_With` detaches cleanly across owner switches and `ui.destroy`; Windows "Open with" runs on a
dedicated STA thread with the parent window; Linux refuses setting a default for `application/octet-stream` and clears
`[Removed Associations]`; `Thumb_Cache` checks renderer identity before drawing; `ui.logo` selects the closest native
size; `setup.logo_make` frees its pixels when texture creation fails.
