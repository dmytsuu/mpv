-- scripts/ffmpeg_cropper.lua
local utils = require 'mp.utils'
local msg = require 'mp.msg'

-- State variables
local start_timestamp = nil
local end_timestamp = nil

-- === CONFIGURATION ===
local home = os.getenv("USERPROFILE") or os.getenv("HOME")
local desktop_path = utils.join_path(home, "OneDrive/Desktop") 
local info = utils.file_info(desktop_path)
if not info then
    desktop_path = utils.join_path(home, "Desktop")
end

function set_start()
    start_timestamp = mp.get_property_number("time-pos")
    if start_timestamp then
        mp.osd_message(string.format("Cut Start Set: %.3f", start_timestamp))
    end
end

function set_end()
    end_timestamp = mp.get_property_number("time-pos")
    if end_timestamp then
        mp.osd_message(string.format("Cut End Set: %.3f", end_timestamp))
    end
end

function convert()
    local input_path = mp.get_property("path")
    local filename = mp.get_property("filename")
    
    if not input_path then 
        mp.osd_message("No file loaded", 2)
        return 
    end

    -- 1. Generate Unique Output Filename
    local name = filename:match("(.+)%.[^%.]+$") or filename
    local ext = "mp4" 
    local unique_name = string.format("%s_%d.%s", name, os.time(), ext)
    local output_file = utils.join_path(desktop_path, unique_name)

    -- 2. Prepare Windows Paths
    local clean_input = input_path:gsub("/", "\\")
    local clean_output = output_file:gsub("/", "\\")

    -- 3. Build FFmpeg Arguments
    local pre_input_args = ""
    local post_input_args = ""
    
    -- FAST SEEK: -ss goes BEFORE input
    if start_timestamp then
        pre_input_args = pre_input_args .. " -ss " .. string.format("%.3f", start_timestamp)
    end
    
    -- DURATION: -t goes AFTER input
    if end_timestamp then
        local duration = nil
        if start_timestamp and end_timestamp > start_timestamp then
            duration = end_timestamp - start_timestamp
        elseif not start_timestamp then
            duration = end_timestamp
        end
        
        if duration then
            post_input_args = post_input_args .. " -t " .. string.format("%.3f", duration)
        end
    end

    -- Identify Selected Tracks (Video & Audio)
    local track_list = mp.get_property_native("track-list")
    local map_args = ""
    local video_found = false
    
    -- Find selected video
    for _, track in ipairs(track_list) do
        if track.type == "video" and track.selected then
            map_args = map_args .. " -map 0:" .. track["ff-index"]
            video_found = true
            break
        end
    end
    
    if not video_found then
        map_args = map_args .. " -map 0:v:0"
    end

    -- Find selected audio
    for _, track in ipairs(track_list) do
        if track.type == "audio" and track.selected then
            map_args = map_args .. " -map 0:" .. track["ff-index"]
            break
        end
    end

    -- Encoding Options
    -- [CHANGE] Increased audio bitrate to 320k for high quality
    local opts = map_args .. " -c:v av1_nvenc -preset p7 -tune hq -multipass fullres -rc constqp -cq 25 -pix_fmt p010le -c:a aac -b:a 320k"

    -- 4. GENERATE BATCH FILE
    local batch_content = string.format([[
@echo off
title FFmpeg Processing
echo.
echo Input:  "%s"
echo Output: "%s"
echo.
echo Waiting 1 second...
timeout /t 1 >nul

echo Starting Conversion...
ffmpeg -y -hide_banner -stats %s -i "%s" %s %s "%s"

if %%errorlevel%% neq 0 (
    echo.
    echo ==========================================
    echo ERROR: Conversion failed!
    echo ==========================================
    pause
) else (
    echo.
    echo ==========================================
    echo SUCCESS: Saved as %s
    echo ==========================================
    timeout /t 5
)

REM Self-delete this batch file
del "%%~f0" & exit
]], clean_input, clean_output, pre_input_args, clean_input, post_input_args, opts, clean_output, unique_name)

    -- 5. Write and Run Batch File
    local temp_bat = os.getenv("TEMP") .. "\\mpv_job_" .. os.time() .. ".bat"
    local file = io.open(temp_bat, "w")
    if not file then
        mp.osd_message("Error: Could not write temp batch file", 3)
        return
    end
    file:write(batch_content)
    file:close()

    mp.osd_message("Job Started: " .. unique_name, 3)
    print("Batch file created: " .. temp_bat)

    mp.command_native({
        name = "subprocess",
        args = {"cmd", "/c", "start", "", temp_bat},
        detach = true
    })
end

-- Register messages
mp.register_script_message("crop-set-start", set_start)
mp.register_script_message("crop-set-end", set_end)
mp.register_script_message("crop-convert", convert)

print("FFmpeg Cropper (Fast Seek) Loaded")