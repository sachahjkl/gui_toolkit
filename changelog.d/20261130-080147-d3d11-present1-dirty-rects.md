type: Changed

**Direct3D 11 partial presentation**: switched swap chains from `FLIP_DISCARD` to `FLIP_SEQUENTIAL`, copying only dirty rectangles to the back buffer and passing them to `IDXGISwapChain1::Present1` when flip-model rules allow (full-frame on first present, after resize or `SetSourceSize`, and with tearing); added `render.present_damage_last`.
