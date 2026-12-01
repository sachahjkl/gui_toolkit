type: Fixed

**Vulkan with an older loader**: a device whose loader offers only the EXT surface maintenance extension takes the EXT swapchain
maintenance one too; it took the KHR one, which the validation layer refused (seen with LunarG's 1.4.309 loader on Windows).
