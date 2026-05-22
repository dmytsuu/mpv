-- scripts/ffmpeg_cropper.lua
local utils = require 'mp.utils'
local msg = require 'mp.msg'
local input = require 'mp.input'

-- === CONFIGURATION ===
local home = os.getenv("USERPROFILE") or os.getenv("HOME")
local desktop_path = utils.join_path(home, "OneDrive/Desktop")
if not utils.file_info(desktop_path) then
    desktop_path = utils.join_path(home, "Desktop")
end

-- State variables
local start_timestamp = nil
local end_timestamp = nil
local custom_title = nil

function set_start()
    start_timestamp = mp.get_property_number("time-pos")
    if start_timestamp then
        mp.osd_message(string.format("Cut Start: %.3f", start_timestamp))
    end
end

function set_end()
    end_timestamp = mp.get_property_number("time-pos")
    if end_timestamp then
        mp.osd_message(string.format("Cut End: %.3f", end_timestamp))
    end
end

function set_title()
    input.get({
        prompt = "Output title (empty to clear):",
        default_text = custom_title or "",
        submit = function(text)
            if text and text ~= "" then
                custom_title = text:gsub('[\\/:*?"<>|&]', '_')
                mp.osd_message("Title: " .. custom_title, 3)
            else
                custom_title = nil
                mp.osd_message("Title cleared", 2)
            end
        end,
    })
end

-- Helper function to generate batch logic
function create_batch(codec_opts, suffix)
    local input_path = mp.get_property("path")
    local filename = mp.get_property("filename")
    
    if not input_path then 
        mp.osd_message("No file loaded", 2)
        return 
    end

    -- Generate Output Filename
    local name
    if custom_title and custom_title ~= "" then
        name = custom_title
    else
        name = filename:match("(.+)%.[^%.]+$") or filename
    end
    local ext = "mp4"
    local tc_prefix = ""
    if start_timestamp and start_timestamp > 0 then
        local h = math.floor(start_timestamp / 3600)
        local m = math.floor((start_timestamp % 3600) / 60)
        local s = math.floor(start_timestamp % 60)
        tc_prefix = string.format("%02d-%02d-%02d ", h, m, s)
    end
    local unique_name
    if custom_title and custom_title ~= "" then
        unique_name = string.format("%s%s.%s", tc_prefix, name, ext)
    else
        unique_name = string.format("%s%s_%s_%d.%s", tc_prefix, name, suffix, os.time(), ext)
    end
    local output_file = utils.join_path(desktop_path, unique_name)

    -- Prepare Windows Paths
    local clean_input = input_path:gsub("/", "\\")
    local clean_output = output_file:gsub("/", "\\")
    
    -- Build FFmpeg Arguments
    local pre_input_args = ""
    local post_input_args = ""
    
    -- 1. FAST SEEK (Start Time)
    if start_timestamp then
        pre_input_args = pre_input_args .. " -ss " .. string.format("%.3f", start_timestamp)
    end
    
    -- 2. DURATION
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

    -- 3. MAPPING & MIXING (Dynamic Audio Selection)
    local map_args = ""
    local filter_complex_args = ""
    
    -- Check if mpv is currently mixing audio using the lavfi-complex property
    local current_lavfi = mp.get_property("lavfi-complex", "")
    local is_mixing = current_lavfi:find("amix") ~= nil

    if is_mixing then
        -- Tell FFmpeg to mix the first two audio streams into one
        filter_complex_args = " -filter_complex \"[0:a:0][0:a:1]amix=inputs=2[a]\""
        map_args = " -map 0:v:0 -map \"[a]\""
    else
        -- Fallback to original single track selection
        local selected_audio_map = "0:a:0" 
        local tracks_count = mp.get_property_number("track-list/count", 0)
        local a_idx = 0
        
        for i = 0, tracks_count - 1 do
            local track_type = mp.get_property(string.format("track-list/%d/type", i))
            if track_type == "audio" then
                local selected = mp.get_property(string.format("track-list/%d/selected", i))
                if selected == "yes" then
                    selected_audio_map = "0:a:" .. a_idx
                    break
                end
                a_idx = a_idx + 1
            end
        end
        map_args = string.format(" -map 0:v:0 -map %s", selected_audio_map)
    end

    local final_opts = filter_complex_args .. map_args .. " " .. codec_opts

-- BATCH CONTENT
local batch_content = string.format([[
    @echo off
    chcp 65001 >nul
    title FFmpeg Processing (%s)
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
        echo ERROR: Conversion failed!
        pause
    ) else (
        echo.
        echo SUCCESS: Saved as "%s"
        timeout /t 5
    )
    del "%%~f0" & exit
    ]], suffix, clean_input, clean_output, pre_input_args, clean_input, post_input_args, final_opts, clean_output, unique_name)

    -- Write and Run
    local rand_id = math.random(1000, 9999)
    local temp_bat = os.getenv("TEMP") .. "\\mpv_job_" .. suffix .. "_" .. os.time() .. "_" .. rand_id .. ".bat"

    local file = io.open(temp_bat, "wb")
    if not file then
        mp.osd_message("Error: Could not write temp batch file", 3)
        return
    end
    file:write(string.char(0xEF, 0xBB, 0xBF))
    file:write(batch_content:gsub("\n", "\r\n"))
    file:close()

    mp.osd_message("Job Started (" .. suffix .. "): " .. unique_name, 3)
    custom_title = nil

    mp.command_native({
        name = "subprocess",
        args = {"cmd", "/c", "start", "", temp_bat},
        detach = true
    })
end

-- === CONVERT FUNCTIONS ===
function convert_original()
    local opts = "-c:v av1_nvenc -preset p7 -tune hq -multipass fullres -rc constqp -cq 25 -pix_fmt p010le -c:a aac -b:a 320k"
    create_batch(opts, "AV1")
end

function convert_hd()
    local opts = "-c:v h264_nvenc -preset p7 -rc constqp -qp 20 -vf \"fps=60,scale=-2:720\" -pix_fmt yuv420p -c:a aac -ac 2 -b:a 320k"
    create_batch(opts, "720p_AVC")
end

function convert_tiktok()
    local opts = "-c:v h264_nvenc -preset p7 -rc constqp -qp 23 -vf \"crop=ih*(9/16):ih,scale=720:1280,setsar=1,fps=60\" -pix_fmt yuv420p -c:a aac -b:a 320k"
    create_batch(opts, "TikTok")
end

function convert_mp3()
    local input_path = mp.get_property("path")
    local filename = mp.get_property("filename")

    if not input_path then
        mp.osd_message("No file loaded", 2)
        return
    end

    local name
    if custom_title and custom_title ~= "" then
        name = custom_title
    else
        name = filename:match("(.+)%.[^%.]+$") or filename
    end
    local tc_prefix = ""
    if start_timestamp and start_timestamp > 0 then
        local h = math.floor(start_timestamp / 3600)
        local m = math.floor((start_timestamp % 3600) / 60)
        local s = math.floor(start_timestamp % 60)
        tc_prefix = string.format("%02d-%02d-%02d ", h, m, s)
    end
    local unique_name = string.format("%s%s_MP3_%d.mp3", tc_prefix, name, os.time())
    local output_file = utils.join_path(desktop_path, unique_name)

    local clean_input = input_path:gsub("/", "\\")
    local clean_output = output_file:gsub("/", "\\")

    local pre_input_args = ""
    local post_input_args = ""

    if start_timestamp then
        pre_input_args = pre_input_args .. " -ss " .. string.format("%.3f", start_timestamp)
    end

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

    local selected_audio_map = "0:a:0"
    local tracks_count = mp.get_property_number("track-list/count", 0)
    local a_idx = 0
    for i = 0, tracks_count - 1 do
        local track_type = mp.get_property(string.format("track-list/%d/type", i))
        if track_type == "audio" then
            local selected = mp.get_property(string.format("track-list/%d/selected", i))
            if selected == "yes" then
                selected_audio_map = "0:a:" .. a_idx
                break
            end
            a_idx = a_idx + 1
        end
    end

    local codec_opts = string.format("-vn -map %s -c:a libmp3lame -b:a 320k", selected_audio_map)

    local batch_content = string.format([[
@echo off
chcp 65001 >nul
title FFmpeg Processing (MP3)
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
    echo ERROR: Conversion failed!
    pause
) else (
    echo.
    echo SUCCESS: Saved as "%s"
    timeout /t 5
)
del "%%~f0" & exit
]], clean_input, clean_output, pre_input_args, clean_input, post_input_args, codec_opts, clean_output, unique_name)

    local rand_id = math.random(1000, 9999)
    local temp_bat = os.getenv("TEMP") .. "\\mpv_job_MP3_" .. os.time() .. "_" .. rand_id .. ".bat"

    local file = io.open(temp_bat, "wb")
    if not file then
        mp.osd_message("Error: Could not write temp batch file", 3)
        return
    end
    file:write(string.char(0xEF, 0xBB, 0xBF))
    file:write(batch_content:gsub("\n", "\r\n"))
    file:close()

    mp.osd_message("Job Started (MP3): " .. unique_name, 3)
    custom_title = nil

    mp.command_native({
        name = "subprocess",
        args = {"cmd", "/c", "start", "", temp_bat},
        detach = true
    })
end

-- Register messages
mp.register_script_message("crop-set-start", set_start)
mp.register_script_message("crop-set-end", set_end)
mp.register_script_message("crop-set-title", set_title)
mp.register_script_message("crop-convert", convert_original)
mp.register_script_message("crop-convert-hd", convert_hd)
mp.register_script_message("crop-convert-tiktok", convert_tiktok)
mp.register_script_message("crop-convert-mp3", convert_mp3)

-- === NEW FUNCTION: WEB VOD DOWNLOAD (720p YOUTUBE/TWITCH) ===
function download_web_720p()
    local input_path = mp.get_property("path")
    
    if not input_path or not (input_path:find("^http")) then
        mp.osd_message("Error: Not a network stream", 3)
        return
    end

    input_path = input_path:gsub('"', '')

    local t_start = start_timestamp or 0
    local t_end = end_timestamp
    local duration_str = ""
    local section_arg = ""
    
    if t_end then
        section_arg = string.format("*%.4f-%.4f", t_start, t_end)
        duration_str = string.format("%.2f to %.2f", t_start, t_end)
    else
        section_arg = string.format("*%.4f-inf", t_start)
        duration_str = string.format("%.2f to End", t_start)
    end

    local title
    if custom_title and custom_title ~= "" then
        title = custom_title
    else
        title = mp.get_property("media-title") or "web_clip"
        title = title:gsub('[\\/:*?"<>|&]', '_')
    end
    local tc_prefix = ""
    if t_start > 0 then
        local h = math.floor(t_start / 3600)
        local m = math.floor((t_start % 3600) / 60)
        local s = math.floor(t_start % 60)
        tc_prefix = string.format("%02d-%02d-%02d ", h, m, s)
    end
    local filename
    if custom_title and custom_title ~= "" then
        filename = string.format("%s%s.mp4", tc_prefix, title)
    else
        filename = string.format("%s%s_clip_%d.mp4", tc_prefix, title, os.time())
    end
    local output_file = utils.join_path(desktop_path, filename)
    local clean_output = output_file:gsub("/", "\\")

    local batch_content = string.format([[
@echo off
chcp 65001 >nul
title yt-dlp Download (720p)
echo.
echo Video:  "%s"
echo Range:  %s
echo Output: "%s"
echo.
echo Starting Download...
echo.

yt-dlp -f "bestvideo[height<=720]+bestaudio/best[height<=720]/best" --merge-output-format mp4 --download-sections "%s" --force-keyframes-at-cuts -o "%s" "%s"

if %%errorlevel%% neq 0 (
    echo.
    echo [ERROR] Download failed! Check if yt-dlp/ffmpeg is in your PATH.
    pause
) else (
    echo.
    echo [SUCCESS] Saved to Desktop.
    timeout /t 3 >nul
)
del "%%~f0" & exit
]], title, duration_str, clean_output, section_arg, clean_output, input_path)

    local rand_id = math.random(1000, 9999)
    local temp_bat = os.getenv("TEMP") .. "\\mpv_ytdl_" .. os.time() .. "_" .. rand_id .. ".bat"
    
    local file = io.open(temp_bat, "wb")
    if not file then
        mp.osd_message("Error: Write permission denied", 3)
        return
    end
    file:write(string.char(0xEF, 0xBB, 0xBF))  -- UTF-8 BOM: cmd.exe reads file as UTF-8
    file:write(batch_content:gsub("\n", "\r\n"))
    file:close()

    mp.osd_message("Launching Terminal...", 2)
    custom_title = nil

    mp.command_native({
        name = "subprocess",
        args = {"cmd", "/c", "start", "", temp_bat},
        detach = true
    })
end

mp.register_script_message("download-yt", download_web_720p)