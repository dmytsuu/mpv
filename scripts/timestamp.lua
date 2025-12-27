-- MPV Timestamp Logger
-- Press Ctrl+X to save precise timestamp to CSV

local utils = require 'mp.utils'

-- Configuration
local HOTKEY = "Ctrl+x"  -- Change this to any key you prefer

function format_time(seconds)
    if not seconds or seconds < 0 then
        return "00:00:00.000"
    end
    
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    local secs = math.floor(seconds % 60)
    local millisecs = math.floor((seconds % 1) * 1000)
    
    return string.format("%02d:%02d:%02d.%03d", hours, minutes, secs, millisecs)
end

function save_timestamp()
    -- Get current video filename
    local filename = mp.get_property("filename")
    
    if not filename then
        mp.osd_message("No video playing", 2)
        return
    end
    
    -- Get current playback position with millisecond precision
    local time_pos = mp.get_property_number("time-pos")
    
    if not time_pos then
        mp.osd_message("Cannot get playback position", 2)
        return
    end
    
    -- Get video directory
    local video_path = mp.get_property("path")
    local working_dir = mp.get_property("working-directory")
    
    local video_dir = working_dir
    
    if video_path then
        -- Handle absolute paths
        if video_path:match("^[A-Za-z]:[/\\]") or video_path:match("^/") then
            video_dir = video_path:match("^(.+)[/\\][^/\\]+$")
        else
            -- Handle relative paths
            local full_path = utils.join_path(working_dir, video_path)
            video_dir = full_path:match("^(.+)[/\\][^/\\]+$")
        end
    end
    
    if not video_dir then
        video_dir = working_dir
    end
    
    -- CSV file path
    local csv_file = utils.join_path(video_dir, "timestamps.csv")
    
    -- Format timestamp
    local formatted_time = format_time(time_pos)
    
    -- Check if file exists to determine if we need header
    local file_exists = false
    local test_file = io.open(csv_file, "r")
    if test_file then
        file_exists = true
        test_file:close()
    end
    
    -- Open file for appending
    local file, err = io.open(csv_file, "a")
    
    if not file then
        mp.osd_message("Error: Cannot write to file - " .. tostring(err), 3)
        return
    end
    
    -- Write header if new file
    if not file_exists then
        file:write("filename,timestamp\n")
    end
    
    -- Escape quotes in filename
    local escaped_filename = filename:gsub('"', '""')
    
    -- Write CSV row
    file:write('"' .. escaped_filename .. '","' .. formatted_time .. '"\n')
    file:close()
    
    -- Show success message on screen
    mp.osd_message("✓ Timestamp saved: " .. formatted_time, 2)
    
    -- Also print to console
    print(string.format("Timestamp saved: %s, %s", filename, formatted_time))
    print(string.format("File: %s", csv_file))
end
-- [EXISTING CODE ABOVE...]

-- Register the hotkey (Keep this so Ctrl+x still works!)
mp.add_key_binding(HOTKEY, "save_timestamp", save_timestamp)

-- === ADD THIS LINE ===
-- This allows the UI button to trigger the function
mp.register_script_message("save-timestamp", save_timestamp)
-- =====================

print("MPV Timestamp Logger loaded")