-- scripts/ffmpeg_cropper.lua
local utils = require 'mp.utils'
local msg = require 'mp.msg'
local input = require 'mp.input'

-- === PLATFORM ===
local platform = mp.get_property("platform") or ""
local is_windows = platform == "windows"
local temp_dir = os.getenv("TEMP") or os.getenv("TMPDIR") or "/tmp"
local home = os.getenv("USERPROFILE") or os.getenv("HOME") or ""

local desktop_path
if is_windows then
    local onedrive = utils.join_path(home, "OneDrive/Desktop")
    desktop_path = utils.file_info(onedrive) and onedrive or utils.join_path(home, "Desktop")
else
    desktop_path = utils.join_path(home, "Desktop")
end

-- State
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

-- win_cfg / mac_cfg: { opts = "ffmpeg codec args", suffix = "label" }
function create_job(win_cfg, mac_cfg)
    local cfg = is_windows and win_cfg or mac_cfg
    local codec_opts = cfg.opts
    local suffix = cfg.suffix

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

    local pre_input_args = ""
    if start_timestamp then
        pre_input_args = string.format("-ss %.3f", start_timestamp)
    end

    local post_input_args = ""
    if end_timestamp then
        local duration = nil
        if start_timestamp and end_timestamp > start_timestamp then
            duration = end_timestamp - start_timestamp
        elseif not start_timestamp then
            duration = end_timestamp
        end
        if duration then
            post_input_args = string.format("-t %.3f", duration)
        end
    end

    local current_lavfi = mp.get_property("lavfi-complex", "")
    local is_mixing = current_lavfi:find("amix") ~= nil

    local selected_audio_map = "0:a:0"
    if not is_mixing then
        local tracks_count = mp.get_property_number("track-list/count", 0)
        local a_idx = 0
        for i = 0, tracks_count - 1 do
            local track_type = mp.get_property(string.format("track-list/%d/type", i))
            if track_type == "audio" then
                if mp.get_property(string.format("track-list/%d/selected", i)) == "yes" then
                    selected_audio_map = "0:a:" .. a_idx
                    break
                end
                a_idx = a_idx + 1
            end
        end
    end

    local rand_id = math.random(1000, 9999)
    mp.osd_message("Job Started (" .. suffix .. "): " .. unique_name, 3)
    custom_title = nil

    if is_windows then
        local clean_input  = input_path:gsub("/", "\\")
        local clean_output = output_file:gsub("/", "\\")

        local filter_arg = ""
        local map_arg = ""
        if is_mixing then
            filter_arg = ' -filter_complex "[0:a:0][0:a:1]amix=inputs=2[a]"'
            map_arg    = ' -map 0:v:0 -map "[a]"'
        else
            map_arg = string.format(" -map 0:v:0 -map %s", selected_audio_map)
        end

        local post_all = post_input_args .. filter_arg .. map_arg .. " " .. codec_opts

        local batch =
            "@echo off\r\n" ..
            "chcp 65001 >nul\r\n" ..
            "title FFmpeg Processing (" .. suffix .. ")\r\n" ..
            "echo.\r\n" ..
            'echo Input:  "' .. clean_input .. '"\r\n' ..
            'echo Output: "' .. clean_output .. '"\r\n' ..
            "echo.\r\n" ..
            "timeout /t 1 >nul\r\n" ..
            "echo Starting Conversion...\r\n" ..
            'ffmpeg -y -hide_banner -stats ' .. pre_input_args .. ' -i "' .. clean_input .. '" ' .. post_all .. ' "' .. clean_output .. '"\r\n' ..
            "if %errorlevel% neq 0 (\r\n" ..
            "    echo ERROR: Conversion failed!\r\n" ..
            "    pause\r\n" ..
            ") else (\r\n" ..
            '    echo SUCCESS: Saved as "' .. unique_name .. '"\r\n' ..
            "    timeout /t 5\r\n" ..
            ")\r\n" ..
            'del "%~f0" & exit\r\n'

        local temp_bat = temp_dir .. "\\mpv_job_" .. suffix .. "_" .. os.time() .. "_" .. rand_id .. ".bat"
        local file = io.open(temp_bat, "w")
        if not file then
            mp.osd_message("Error: Could not write temp batch file", 3)
            return
        end
        file:write(batch)
        file:close()

        mp.command_native({
            name = "subprocess",
            args = {"cmd", "/c", "start", "", temp_bat},
            detach = true
        })

    else
        -- macOS: shell script opened in Terminal.app via osascript
        local clean_input  = input_path:gsub('"', '\\"')
        local clean_output = output_file:gsub('"', '\\"')

        local filter_arg = ""
        local map_arg = ""
        if is_mixing then
            filter_arg = "-filter_complex '[0:a:0][0:a:1]amix=inputs=2[a]'"
            map_arg    = "-map 0:v:0 -map '[a]'"
        else
            map_arg = string.format("-map 0:v:0 -map %s", selected_audio_map)
        end

        local sh =
            "#!/bin/bash\n" ..
            'echo "Input:  ' .. clean_input .. '"\n' ..
            'echo "Output: ' .. clean_output .. '"\n' ..
            "echo ''\n" ..
            "sleep 1\n" ..
            'ffmpeg -y -hide_banner -stats ' .. pre_input_args .. ' -i "' .. clean_input .. '" ' ..
                post_input_args .. " " .. filter_arg .. " " .. map_arg .. " " .. codec_opts .. ' "' .. clean_output .. '"\n' ..
            "if [ $? -ne 0 ]; then\n" ..
            "    echo ''\n" ..
            "    echo 'ERROR: Conversion failed!'\n" ..
            "    read -r -p 'Press Enter to close...'\n" ..
            "else\n" ..
            "    echo ''\n" ..
            '    echo "SUCCESS: ' .. unique_name .. '"\n' ..
            "    sleep 5\n" ..
            "fi\n"

        local temp_sh = temp_dir .. "/mpv_job_" .. suffix .. "_" .. os.time() .. "_" .. rand_id .. ".sh"
        local file = io.open(temp_sh, "w")
        if not file then
            mp.osd_message("Error: Could not write temp script", 3)
            return
        end
        file:write(sh)
        file:close()
        os.execute("chmod +x " .. temp_sh)

        mp.command_native({
            name = "subprocess",
            args = {"osascript", "-e", 'tell application "Terminal" to do script "' .. temp_sh .. '"'},
            detach = true
        })
    end
end

-- === CONVERT FUNCTIONS ===
function convert_original()
    create_job(
        {
            opts   = "-c:v av1_nvenc -preset p7 -tune hq -multipass fullres -rc constqp -cq 25 -pix_fmt p010le -c:a aac -b:a 320k",
            suffix = "AV1"
        },
        {
            opts   = "-c:v hevc_videotoolbox -q:v 60 -tag:v hvc1 -pix_fmt yuv420p -c:a aac -b:a 320k",
            suffix = "HEVC"
        }
    )
end

function convert_hd()
    create_job(
        {
            opts   = '-c:v h264_nvenc -preset p7 -rc constqp -qp 20 -vf "fps=60,scale=-2:720" -pix_fmt yuv420p -c:a aac -ac 2 -b:a 320k',
            suffix = "720p_AVC"
        },
        {
            opts   = "-c:v h264_videotoolbox -q:v 60 -vf 'fps=60,scale=-2:720' -pix_fmt yuv420p -c:a aac -ac 2 -b:a 320k",
            suffix = "720p"
        }
    )
end

function convert_tiktok()
    create_job(
        {
            opts   = '-c:v h264_nvenc -preset p7 -rc constqp -qp 23 -vf "crop=ih*(9/16):ih,scale=720:1280,setsar=1,fps=60" -pix_fmt yuv420p -c:a aac -b:a 320k',
            suffix = "TikTok"
        },
        {
            opts   = "-c:v h264_videotoolbox -q:v 60 -vf 'crop=ih*(9/16):ih,scale=720:1280,setsar=1,fps=60' -pix_fmt yuv420p -c:a aac -b:a 320k",
            suffix = "TikTok"
        }
    )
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
    local unique_name
    if custom_title and custom_title ~= "" then
        unique_name = string.format("%s%s.mp3", tc_prefix, name)
    else
        unique_name = string.format("%s%s_MP3_%d.mp3", tc_prefix, name, os.time())
    end
    local output_file = utils.join_path(desktop_path, unique_name)

    local pre_input_args = ""
    if start_timestamp then
        pre_input_args = string.format("-ss %.3f", start_timestamp)
    end

    local post_input_args = ""
    if end_timestamp then
        local duration = nil
        if start_timestamp and end_timestamp > start_timestamp then
            duration = end_timestamp - start_timestamp
        elseif not start_timestamp then
            duration = end_timestamp
        end
        if duration then
            post_input_args = string.format("-t %.3f", duration)
        end
    end

    local selected_audio_map = "0:a:0"
    local tracks_count = mp.get_property_number("track-list/count", 0)
    local a_idx = 0
    for i = 0, tracks_count - 1 do
        local track_type = mp.get_property(string.format("track-list/%d/type", i))
        if track_type == "audio" then
            if mp.get_property(string.format("track-list/%d/selected", i)) == "yes" then
                selected_audio_map = "0:a:" .. a_idx
                break
            end
            a_idx = a_idx + 1
        end
    end

    local codec_opts = string.format("-vn -map %s -c:a libmp3lame -b:a 320k", selected_audio_map)
    local rand_id = math.random(1000, 9999)

    mp.osd_message("Job Started (MP3): " .. unique_name, 3)
    custom_title = nil

    if is_windows then
        local clean_input  = input_path:gsub("/", "\\")
        local clean_output = output_file:gsub("/", "\\")

        local batch =
            "@echo off\r\n" ..
            "chcp 65001 >nul\r\n" ..
            "title FFmpeg Processing (MP3)\r\n" ..
            "echo.\r\n" ..
            'echo Input:  "' .. clean_input .. '"\r\n' ..
            'echo Output: "' .. clean_output .. '"\r\n' ..
            "echo.\r\n" ..
            "timeout /t 1 >nul\r\n" ..
            "echo Starting Conversion...\r\n" ..
            'ffmpeg -y -hide_banner -stats ' .. pre_input_args .. ' -i "' .. clean_input .. '" ' .. post_input_args .. " " .. codec_opts .. ' "' .. clean_output .. '"\r\n' ..
            "if %errorlevel% neq 0 (\r\n" ..
            "    echo ERROR: Conversion failed!\r\n" ..
            "    pause\r\n" ..
            ") else (\r\n" ..
            '    echo SUCCESS: Saved as "' .. unique_name .. '"\r\n' ..
            "    timeout /t 5\r\n" ..
            ")\r\n" ..
            'del "%~f0" & exit\r\n'

        local temp_bat = temp_dir .. "\\mpv_job_MP3_" .. os.time() .. "_" .. rand_id .. ".bat"
        local file = io.open(temp_bat, "w")
        if not file then
            mp.osd_message("Error: Could not write temp batch file", 3)
            return
        end
        file:write(batch)
        file:close()

        mp.command_native({
            name = "subprocess",
            args = {"cmd", "/c", "start", "", temp_bat},
            detach = true
        })

    else
        local clean_input  = input_path:gsub('"', '\\"')
        local clean_output = output_file:gsub('"', '\\"')

        local sh =
            "#!/bin/bash\n" ..
            'echo "Input:  ' .. clean_input .. '"\n' ..
            'echo "Output: ' .. clean_output .. '"\n' ..
            "echo ''\n" ..
            "sleep 1\n" ..
            'ffmpeg -y -hide_banner -stats ' .. pre_input_args .. ' -i "' .. clean_input .. '" ' ..
                post_input_args .. " " .. codec_opts .. ' "' .. clean_output .. '"\n' ..
            "if [ $? -ne 0 ]; then\n" ..
            "    echo ''\n" ..
            "    echo 'ERROR: Conversion failed!'\n" ..
            "    read -r -p 'Press Enter to close...'\n" ..
            "else\n" ..
            "    echo ''\n" ..
            '    echo "SUCCESS: ' .. unique_name .. '"\n' ..
            "    sleep 5\n" ..
            "fi\n"

        local temp_sh = temp_dir .. "/mpv_job_MP3_" .. os.time() .. "_" .. rand_id .. ".sh"
        local file = io.open(temp_sh, "w")
        if not file then
            mp.osd_message("Error: Could not write temp script", 3)
            return
        end
        file:write(sh)
        file:close()
        os.execute("chmod +x " .. temp_sh)

        mp.command_native({
            name = "subprocess",
            args = {"osascript", "-e", 'tell application "Terminal" to do script "' .. temp_sh .. '"'},
            detach = true
        })
    end
end

mp.register_script_message("crop-set-start", set_start)
mp.register_script_message("crop-set-end", set_end)
mp.register_script_message("crop-set-title", set_title)
mp.register_script_message("crop-convert", convert_original)
mp.register_script_message("crop-convert-hd", convert_hd)
mp.register_script_message("crop-convert-tiktok", convert_tiktok)
mp.register_script_message("crop-convert-mp3", convert_mp3)

-- === WEB VOD DOWNLOAD ===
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
        section_arg  = string.format("*%.4f-%.4f", t_start, t_end)
        duration_str = string.format("%.2f to %.2f", t_start, t_end)
    else
        section_arg  = string.format("*%.4f-inf", t_start)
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
    local rand_id = math.random(1000, 9999)

    if is_windows then
        local clean_output = output_file:gsub("/", "\\")

        local batch =
            "@echo off\r\n" ..
            "chcp 65001 >nul\r\n" ..
            "title yt-dlp Download (720p)\r\n" ..
            "echo.\r\n" ..
            'echo Video:  "' .. title .. '"\r\n' ..
            "echo Range:  " .. duration_str .. "\r\n" ..
            'echo Output: "' .. clean_output .. '"\r\n' ..
            "echo.\r\n" ..
            "echo Starting Download...\r\n" ..
            "echo.\r\n" ..
            'yt-dlp -f "bestvideo[height<=720]+bestaudio/best[height<=720]/best" --merge-output-format mp4 --download-sections "' .. section_arg .. '" --force-keyframes-at-cuts -o "' .. clean_output .. '" "' .. input_path .. '"\r\n' ..
            "if %errorlevel% neq 0 (\r\n" ..
            "    echo [ERROR] Download failed! Check if yt-dlp/ffmpeg is in your PATH.\r\n" ..
            "    pause\r\n" ..
            ") else (\r\n" ..
            "    echo [SUCCESS] Saved to Desktop.\r\n" ..
            "    timeout /t 3 >nul\r\n" ..
            ")\r\n" ..
            'del "%~f0" & exit\r\n'

        local temp_bat = temp_dir .. "\\mpv_ytdl_" .. os.time() .. "_" .. rand_id .. ".bat"
        local file = io.open(temp_bat, "wb")
        if not file then
            mp.osd_message("Error: Write permission denied", 3)
            return
        end
        file:write(string.char(0xEF, 0xBB, 0xBF))
        file:write(batch)
        file:close()

        mp.command_native({
            name = "subprocess",
            args = {"cmd", "/c", "start", "", temp_bat},
            detach = true
        })

    else
        -- macOS
        local clean_output = output_file:gsub('"', '\\"')
        local clean_url    = input_path:gsub('"', '\\"')

        local sh =
            "#!/bin/bash\n" ..
            'echo "Video:  ' .. title .. '"\n' ..
            'echo "Range:  ' .. duration_str .. '"\n' ..
            'echo "Output: ' .. clean_output .. '"\n' ..
            "echo ''\n" ..
            "echo 'Starting Download...'\n" ..
            "echo ''\n" ..
            "yt-dlp -f 'bestvideo[height<=720]+bestaudio/best[height<=720]/best' --merge-output-format mp4 --download-sections '" .. section_arg .. "' --force-keyframes-at-cuts" ..
            ' -o "' .. clean_output .. '" "' .. clean_url .. '"\n' ..
            "if [ $? -ne 0 ]; then\n" ..
            "    echo '[ERROR] Download failed! Check if yt-dlp/ffmpeg is in your PATH.'\n" ..
            "    read -r -p 'Press Enter to close...'\n" ..
            "else\n" ..
            "    echo '[SUCCESS] Saved to Desktop.'\n" ..
            "    sleep 3\n" ..
            "fi\n"

        local temp_sh = temp_dir .. "/mpv_ytdl_" .. os.time() .. "_" .. rand_id .. ".sh"
        local file = io.open(temp_sh, "w")
        if not file then
            mp.osd_message("Error: Write permission denied", 3)
            return
        end
        file:write(sh)
        file:close()
        os.execute("chmod +x " .. temp_sh)

        mp.command_native({
            name = "subprocess",
            args = {"osascript", "-e", 'tell application "Terminal" to do script "' .. temp_sh .. '"'},
            detach = true
        })
    end
end

mp.register_script_message("download-yt", download_web_720p)
