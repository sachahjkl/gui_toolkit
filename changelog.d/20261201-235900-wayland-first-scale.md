type: Fixed

**The first frame on Wayland at the screen's fractional scale**: a window no longer starts at the screen's whole-number scale and then shrinks or grows a moment later (a 4K screen at 1.875 drew the first frame at 2). Before the compositor says its scale, a window takes the scale of the screen it most likely appears on: the one the compositor names, else the one of the program's window under the pointer or with the keyboard, else the last scale the compositor gave a window.
