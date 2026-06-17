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

-- === METADATA SYSTEM ===
local meta_config_path = utils.join_path(home, "AppData/Roaming/mpv/script-opts/cropper_meta.json")
local predefined_tags = {"clip", "highlight", "music", "tutorial", "gameplay", "funny", "action", "review"}
local meta_state = { tags = {}, comment = "" }

local tag_osd = nil
local tag_menu_active = false
local tag_menu_cursor = 1
local tag_menu_callback = nil

function load_meta_config()
    local f = io.open(meta_config_path, "r")
    if not f then return end
    local content = f:read("*all")
    f:close()
    if not content or content == "" then return end
    local data = utils.parse_json(content)
    if data and data.tags and type(data.tags) == "table" then
        predefined_tags = data.tags
    end
end

function save_meta_config()
    local data = utils.format_json({ tags = predefined_tags })
    if not data then return end
    local f = io.open(meta_config_path, "w")
    if not f then return end
    f:write(data)
    f:close()
end

local function close_tag_menu()
    tag_menu_active = false
    mp.remove_key_binding("tmenu_up")
    mp.remove_key_binding("tmenu_down")
    mp.remove_key_binding("tmenu_toggle")
    mp.remove_key_binding("tmenu_comment")
    mp.remove_key_binding("tmenu_add")
    mp.remove_key_binding("tmenu_del")
    mp.remove_key_binding("tmenu_clear")
    mp.remove_key_binding("tmenu_enter")
    mp.remove_key_binding("tmenu_esc")
    if tag_osd then
        tag_osd.data = ""
        tag_osd:update()
    end
end

local function render_tag_menu()
    if not tag_osd then
        tag_osd = mp.create_osd_overlay("ass-events")
    end
    if not tag_menu_active then
        tag_osd.data = ""
        tag_osd:update()
        return
    end
    local b = "{\\an7\\pos(15,15)\\fs13\\bord1\\shad0}"
    b = b .. "{\\c&H00DDFF&\\b1}METADATA EDITOR{\\b0\\c&HFFFFFF&}\\N"
    b = b .. "{\\c&H444444&}────────────────────{\\c&HFFFFFF&}\\N\\N"
    b = b .. "{\\c&HFFCC44&\\b1}TAGS:{\\b0\\c&HFFFFFF&}\\N"
    if #predefined_tags == 0 then
        b = b .. "  {\\c&H888888&\\i1}(empty - press a to add){\\i0\\c&HFFFFFF&}\\N"
    else
        for i, tag in ipairs(predefined_tags) do
            local is_cur = (i == tag_menu_cursor)
            local is_sel = meta_state.tags[tag] == true
            local c_arr = is_cur and "{\\c&H00FF88&}" or "{\\c&H333333&}"
            local c_chk = is_sel and "{\\c&H44FF44&}" or "{\\c&H666666&}"
            local c_tag = is_cur and "{\\c&H00FF88&}" or (is_sel and "{\\c&HBBFFBB&}" or "{\\c&HDDDDDD&}")
            b = b .. c_arr .. (is_cur and "> " or "  ")
            b = b .. c_chk .. (is_sel and "[x] " or "[ ] ")
            b = b .. c_tag .. tag .. "{\\c&HFFFFFF&}\\N"
        end
    end
    local cmt = meta_state.comment ~= ""
        and ("{\\c&HCCCCCC&}" .. meta_state.comment)
        or "{\\c&H888888&\\i1}(empty){\\i0}"
    b = b .. "\\N{\\c&HFFCC44&\\b1}COMMENT:{\\b0} " .. cmt .. "{\\c&HFFFFFF&}\\N"
    b = b .. "\\N{\\c&H444444&}────────────────────{\\c&HFFFFFF&}\\N"
    b = b .. "{\\fs11\\c&H888888&\\i1}UP/DN nav  SPC toggle  c comment  a add  d del  x clear  ENTER convert HD  ESC cancel{\\i0}"
    tag_osd.data = b
    tag_osd:update()
end

local function open_tag_menu(on_done)
    tag_menu_active = true
    if #predefined_tags > 0 then
        tag_menu_cursor = math.max(1, math.min(tag_menu_cursor, #predefined_tags))
    else
        tag_menu_cursor = 1
    end
    tag_menu_callback = on_done

    mp.add_forced_key_binding("UP", "tmenu_up", function()
        if #predefined_tags > 0 then
            tag_menu_cursor = tag_menu_cursor > 1 and tag_menu_cursor - 1 or #predefined_tags
        end
        render_tag_menu()
    end)
    mp.add_forced_key_binding("DOWN", "tmenu_down", function()
        if #predefined_tags > 0 then
            tag_menu_cursor = tag_menu_cursor < #predefined_tags and tag_menu_cursor + 1 or 1
        end
        render_tag_menu()
    end)
    mp.add_forced_key_binding("SPACE", "tmenu_toggle", function()
        local tag = predefined_tags[tag_menu_cursor]
        if tag then
            if meta_state.tags[tag] then meta_state.tags[tag] = nil
            else meta_state.tags[tag] = true end
        end
        render_tag_menu()
    end)
    mp.add_forced_key_binding("c", "tmenu_comment", function()
        local cb = tag_menu_callback
        close_tag_menu()
        input.get({
            prompt = "Comment:",
            default_text = meta_state.comment,
            submit = function(text)
                meta_state.comment = text or ""
                open_tag_menu(cb)
            end,
            cancel = function() open_tag_menu(cb) end,
        })
    end)
    mp.add_forced_key_binding("a", "tmenu_add", function()
        local cb = tag_menu_callback
        close_tag_menu()
        input.get({
            prompt = "New tag:",
            submit = function(text)
                if text and text ~= "" then
                    local nt = text:lower()
                        :gsub("[^%w%-%_]", "_")
                        :gsub("_+", "_")
                        :gsub("^_+", "")
                        :gsub("_+$", "")
                    local exists = false
                    for _, t in ipairs(predefined_tags) do
                        if t == nt then exists = true; break end
                    end
                    if not exists and nt ~= "" then
                        table.insert(predefined_tags, nt)
                        tag_menu_cursor = #predefined_tags
                        save_meta_config()
                    end
                end
                open_tag_menu(cb)
            end,
            cancel = function() open_tag_menu(cb) end,
        })
    end)
    mp.add_forced_key_binding("d", "tmenu_del", function()
        if #predefined_tags == 0 then return end
        local tag = predefined_tags[tag_menu_cursor]
        if tag then
            meta_state.tags[tag] = nil
            table.remove(predefined_tags, tag_menu_cursor)
            local n = #predefined_tags
            tag_menu_cursor = n == 0 and 1 or math.max(1, math.min(tag_menu_cursor, n))
            save_meta_config()
        end
        render_tag_menu()
    end)
    mp.add_forced_key_binding("x", "tmenu_clear", function()
        meta_state.tags = {}
        meta_state.comment = ""
        render_tag_menu()
    end)
    mp.add_forced_key_binding("ENTER", "tmenu_enter", function()
        local cb = tag_menu_callback
        close_tag_menu()
        if cb then cb() end
    end)
    mp.add_forced_key_binding("ESC", "tmenu_esc", function()
        close_tag_menu()
    end)
    render_tag_menu()
end

function edit_metadata()
    open_tag_menu(convert_hd)
end

-- =============================================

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

    local base_name
    if custom_title and custom_title ~= "" then
        base_name = custom_title
    else
        base_name = filename:match("(.+)%.[^%.]+$") or filename
    end

    local ext = "mp4"
    local tag_list = {}
    for tag, v in pairs(meta_state.tags) do
        if v then table.insert(tag_list, tag) end
    end
    table.sort(tag_list)
    local name = #tag_list > 0 and table.concat(tag_list, ", ") or base_name
    local has_fixed = (custom_title and custom_title ~= "") or #tag_list > 0
    local unique_name
    if has_fixed then
        unique_name = string.format("%s.%s", name, ext)
    else
        unique_name = string.format("%s_%s_%d.%s", name, suffix, os.time(), ext)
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

    local selected_audio_map = nil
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
        elseif selected_audio_map then
            map_arg = string.format(" -map 0:v:0 -map %s", selected_audio_map)
        else
            map_arg = " -map 0:v:0 -an"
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
        elseif selected_audio_map then
            map_arg = string.format("-map 0:v:0 -map %s", selected_audio_map)
        else
            map_arg = "-map 0:v:0 -an"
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

    local base_name
    if custom_title and custom_title ~= "" then
        base_name = custom_title
    else
        base_name = filename:match("(.+)%.[^%.]+$") or filename
    end
    local tag_list = {}
    for tag, v in pairs(meta_state.tags) do
        if v then table.insert(tag_list, tag) end
    end
    table.sort(tag_list)
    local name = #tag_list > 0 and table.concat(tag_list, ", ") or base_name
    local has_fixed = (custom_title and custom_title ~= "") or #tag_list > 0
    local unique_name
    if has_fixed then
        unique_name = string.format("%s.mp3", name)
    else
        unique_name = string.format("%s_MP3_%d.mp3", name, os.time())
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

    local selected_audio_map = nil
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

    if not selected_audio_map then
        mp.osd_message("MP3 export: no audio track", 3)
        return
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
mp.register_script_message("crop-meta-edit", edit_metadata)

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
    local filename
    if custom_title and custom_title ~= "" then
        filename = string.format("%s.mp4", title)
    else
        filename = string.format("%s_clip_%d.mp4", title, os.time())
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

-- Load predefined tags from config on startup
load_meta_config()
