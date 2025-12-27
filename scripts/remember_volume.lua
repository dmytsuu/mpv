-- Script to save and restore global volume across sessions
local utils = require 'mp.utils'
local state_file = mp.command_native({"expand-path", "~~/volume_state.dat"})

-- Load volume when a file starts
mp.register_event("file-loaded", function()
    local file = io.open(state_file, "r")
    if file then
        local saved_vol = file:read("*number")
        if saved_vol then
            mp.set_property_number("volume", saved_vol)
        end
        file:close()
    end
end)

-- Save volume when the player closes
mp.register_event("shutdown", function()
    local current_vol = mp.get_property_number("volume")
    local file = io.open(state_file, "w")
    if file then
        file:write(current_vol)
        file:close()
    end
end)