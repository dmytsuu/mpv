-- scripts/ffmpeg_cropper.lua
local utils = require 'mp.utils'
local msg = require 'mp.msg'
local input = require 'mp.input'
local options = require 'mp.options'

-- Override in script-opts/ffmpeg_cropper.conf
local opts = {
    encoder = "auto", -- Windows hardware encoder: auto, nvenc (NVIDIA) or amf (AMD)
}
options.read_options(opts, "ffmpeg_cropper")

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

-- === WINDOWS HARDWARE ENCODERS ===
local WIN_ENCODERS = {
    nvenc = {
        av1     = "-c:v av1_nvenc -preset p7 -tune hq -multipass fullres -rc constqp -cq 25 -pix_fmt p010le",
        av1_src = "-c:v av1_nvenc -preset p7 -rc constqp -cq 25 -pix_fmt p010le",
        hevc    = "-c:v hevc_nvenc -preset p7 -rc constqp -qp 22 -pix_fmt yuv420p",
        h264    = "-c:v h264_nvenc -preset p7 -rc constqp -qp %d -pix_fmt yuv420p",
    },
    -- AMF ignores -qp, it needs per-frame-type values. AV1 QP scale is 0-255.
    amf = {
        av1     = "-c:v av1_amf -quality high_quality -rc cqp -qp_i 100 -qp_p 100 -qp_b 100 -pix_fmt p010le",
        av1_src = "-c:v av1_amf -quality high_quality -rc cqp -qp_i 100 -qp_p 100 -qp_b 100 -pix_fmt p010le",
        hevc    = "-c:v hevc_amf -quality quality -rc cqp -qp_i 22 -qp_p 22 -pix_fmt yuv420p",
        h264    = "-c:v h264_amf -quality quality -rc cqp -qp_i %d -qp_p %d -qp_b %d -pix_fmt yuv420p",
    },
}

-- The encoder runtime DLLs ship with the GPU drivers. NVIDIA wins when both
-- exist (e.g. GeForce card + Ryzen integrated graphics).
local function detect_win_encoder()
    if WIN_ENCODERS[opts.encoder] then return opts.encoder end
    local sys32 = (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\"
    if utils.file_info(sys32 .. "nvEncodeAPI64.dll") then return "nvenc" end
    if utils.file_info(sys32 .. "amfrt64.dll") then return "amf" end
    return "nvenc"
end

local win_encoder = is_windows and detect_win_encoder() or "nvenc"
msg.verbose("Windows encoder: " .. win_encoder)

local function win_codec(kind, qp)
    local args = WIN_ENCODERS[win_encoder][kind]
    return qp and (args:gsub("%%d", tostring(qp))) or args
end

-- State
local start_timestamp = nil
local end_timestamp = nil
local custom_title = nil
local clips = {} -- committed multi-clip segments: { {s=start, e=end}, ... }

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

function add_clip()
    if not start_timestamp or not end_timestamp then
        mp.osd_message("Need start+end to add clip", 2)
        return
    end
    if end_timestamp <= start_timestamp then
        mp.osd_message("End must be after start", 2)
        return
    end
    table.insert(clips, {s = start_timestamp, e = end_timestamp})
    local idx = #clips
    mp.commandv("script-message", "add_chapter", tostring(start_timestamp), "Clip " .. idx .. " start")
    mp.commandv("script-message", "add_chapter", tostring(end_timestamp), "Clip " .. idx .. " end")
    start_timestamp = nil
    end_timestamp = nil
    mp.osd_message(string.format("Clip %d added (%d total)", idx, #clips), 2)
end

function remove_last_clip()
    if #clips == 0 then
        mp.osd_message("No clips to remove", 2)
        return
    end
    table.remove(clips)
    mp.osd_message(string.format("Last clip removed (%d left)", #clips), 2)
end

function clear_clips()
    clips = {}
    start_timestamp = nil
    end_timestamp = nil
    mp.osd_message("Clips cleared", 2)
end

-- Committed clips plus the in-progress start/end pair, used as the segment
-- list for export. The pending pair only joins when clips[] is empty (legacy
-- single, possibly open-ended clip) or when it is itself a closed pair.
local function get_effective_clips()
    local list = {}
    for _, c in ipairs(clips) do table.insert(list, c) end
    if #list == 0 then
        if start_timestamp or end_timestamp then
            table.insert(list, {s = start_timestamp, e = end_timestamp})
        end
    elseif start_timestamp and end_timestamp and end_timestamp > start_timestamp then
        table.insert(list, {s = start_timestamp, e = end_timestamp})
    end
    return list
end

function set_title()
    input.get({
        prompt = "Output title (empty to clear):",
        default_text = custom_title or "",
        submit = function(text)
            if text and text ~= "" then
                custom_title = text:gsub('[\\/:*?"<>|&%%]', '_')
                mp.osd_message("Title: " .. custom_title, 3)
            else
                custom_title = nil
                mp.osd_message("Title cleared", 2)
            end
        end,
    })
end

-- cmd expands %VAR% even inside quotes, so a literal % (e.g. "100%" in a title
-- or %20 in a URL) must be doubled before it goes into a .bat file.
local function bat_esc(s)
    return (s:gsub("%%", "%%%%"))
end

-- Builds everything after "ffmpeg -y -hide_banner -stats " through the output
-- path. q is the quote char ('"' Windows, "'" macOS) used around filter_complex
-- and -map bracket labels — Windows batch and bash both parse those directly
-- otherwise. -i/output paths are always wrapped in literal double quotes since
-- both shells accept that.
function build_ffmpeg_args(clean_input, clean_output, codec_opts, vf_chain, af_chain, is_mixing, selected_audio_idx, q)
    local effective_clips = get_effective_clips()
    local has_audio = is_mixing or selected_audio_idx ~= nil

    if #effective_clips <= 1 then
        local clip = effective_clips[1] or {}
        local pre = clip.s and string.format("-ss %.3f", clip.s) or ""
        local post = ""
        if clip.e then
            local duration = nil
            if clip.s and clip.e > clip.s then duration = clip.e - clip.s
            elseif not clip.s then duration = clip.e end
            if duration then post = string.format("-t %.3f", duration) end
        end

        local filter_arg, map_arg = "", ""
        if is_mixing then
            local graph = "[0:a:0][0:a:1]amix=inputs=2[a]"
            local a_label = "a"
            if af_chain ~= "" then
                graph = graph .. ";[a]" .. af_chain .. "[aout]"
                a_label = "aout"
            end
            filter_arg = string.format(" -filter_complex %s%s%s", q, graph, q)
            map_arg = string.format(" -map 0:v:0 -map %s[%s]%s", q, a_label, q)
        elseif selected_audio_idx then
            map_arg = string.format(" -map 0:v:0 -map 0:a:%d", selected_audio_idx)
            if af_chain ~= "" then
                map_arg = map_arg .. string.format(" -af %s%s%s", q, af_chain, q)
            end
        else
            map_arg = " -map 0:v:0 -an"
        end

        local vf_flag = vf_chain ~= "" and string.format(" -vf %s%s%s", q, vf_chain, q) or ""

        return string.format('%s -i "%s" %s%s%s%s %s "%s"',
            pre, clean_input, post, filter_arg, map_arg, vf_flag, codec_opts, clean_output)
    end

    -- Multi-clip: reopen the same input once per clip with its own -ss/-t,
    -- then concat the trimmed segments into one output.
    local inputs_str, concat_inputs, pre_filters = "", "", ""
    for i, clip in ipairs(effective_clips) do
        local idx = i - 1
        local duration = clip.e - clip.s
        inputs_str = inputs_str .. string.format(' -ss %.3f -t %.3f -i "%s"', clip.s, duration, clean_input)
        if is_mixing then
            local label = "a" .. idx
            pre_filters = pre_filters .. string.format("[%d:a:0][%d:a:1]amix=inputs=2[%s];", idx, idx, label)
            concat_inputs = concat_inputs .. string.format("[%d:v:0][%s]", idx, label)
        elseif selected_audio_idx then
            concat_inputs = concat_inputs .. string.format("[%d:v:0][%d:a:%d]", idx, idx, selected_audio_idx)
        else
            concat_inputs = concat_inputs .. string.format("[%d:v:0]", idx)
        end
    end

    local n = #effective_clips
    local concat_filter = has_audio
        and string.format("%sconcat=n=%d:v=1:a=1[ccv][cca]", concat_inputs, n)
        or string.format("%sconcat=n=%d:v=1:a=0[ccv]", concat_inputs, n)

    local outv_label = "ccv"
    local vf_stage = ""
    if vf_chain ~= "" then
        vf_stage = ";[ccv]" .. vf_chain .. "[outv]"
        outv_label = "outv"
    end

    local outa_label = "cca"
    local af_stage = ""
    if has_audio and af_chain ~= "" then
        af_stage = ";[cca]" .. af_chain .. "[outa]"
        outa_label = "outa"
    end

    local full_filter = pre_filters .. concat_filter .. vf_stage .. af_stage
    local map_arg = string.format(" -map %s[%s]%s", q, outv_label, q)
    if has_audio then
        map_arg = map_arg .. string.format(" -map %s[%s]%s", q, outa_label, q)
    end

    return string.format('%s -filter_complex %s%s%s%s %s "%s"',
        inputs_str, q, full_filter, q, map_arg, codec_opts, clean_output)
end

-- win_cfg / mac_cfg: { vf = "filter chain, no -vf flag", af = "audio filter chain, no -af flag",
-- codec = "ffmpeg codec args", suffix = "label", ext = "output extension (default mp4)" }
function create_job(win_cfg, mac_cfg)
    local cfg = is_windows and win_cfg or mac_cfg
    local codec_opts = cfg.codec
    local vf_chain = cfg.vf or ""
    local af_chain = cfg.af or ""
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

    local ext = cfg.ext or "mp4"
    local tag_list = {}
    for tag, v in pairs(meta_state.tags) do
        if v then table.insert(tag_list, tag) end
    end
    table.sort(tag_list)
    local name = #tag_list > 0 and table.concat(tag_list, ", ") or base_name
    local has_fixed = (custom_title and custom_title ~= "") or #tag_list > 0
    local unique_name
    if has_fixed then
        unique_name = string.format("%s_%d.%s", name, os.time(), ext)
    else
        unique_name = string.format("%s_%s_%d.%s", name, suffix, os.time(), ext)
    end
    local output_file = utils.join_path(desktop_path, unique_name)

    local current_lavfi = mp.get_property("lavfi-complex", "")
    local is_mixing = current_lavfi:find("amix") ~= nil

    local selected_audio_idx = nil
    if not is_mixing then
        local tracks_count = mp.get_property_number("track-list/count", 0)
        local a_idx = 0
        for i = 0, tracks_count - 1 do
            local track_type = mp.get_property(string.format("track-list/%d/type", i))
            if track_type == "audio" then
                if mp.get_property(string.format("track-list/%d/selected", i)) == "yes" then
                    selected_audio_idx = a_idx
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
        local clean_input  = bat_esc(input_path:gsub("/", "\\"))
        local clean_output = bat_esc(output_file:gsub("/", "\\"))
        local ffmpeg_args = build_ffmpeg_args(clean_input, clean_output, codec_opts, vf_chain, af_chain, is_mixing, selected_audio_idx, '"')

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
            'ffmpeg -y -hide_banner -stats ' .. ffmpeg_args .. '\r\n' ..
            "if %errorlevel% neq 0 (\r\n" ..
            "    echo ERROR: Conversion failed!\r\n" ..
            "    pause\r\n" ..
            ") else (\r\n" ..
            '    echo SUCCESS: Saved as "' .. bat_esc(unique_name) .. '"\r\n' ..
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
        local ffmpeg_args = build_ffmpeg_args(clean_input, clean_output, codec_opts, vf_chain, af_chain, is_mixing, selected_audio_idx, "'")

        local sh =
            "#!/bin/bash\n" ..
            'echo "Input:  ' .. clean_input .. '"\n' ..
            'echo "Output: ' .. clean_output .. '"\n' ..
            "echo ''\n" ..
            "sleep 1\n" ..
            'ffmpeg -y -hide_banner -stats ' .. ffmpeg_args .. '\n' ..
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
            codec  = win_codec("av1") .. " -c:a aac -b:a 320k",
            suffix = "AV1"
        },
        {
            codec  = "-c:v hevc_videotoolbox -q:v 60 -tag:v hvc1 -pix_fmt yuv420p -c:a aac -b:a 320k",
            suffix = "HEVC"
        }
    )
end

function convert_hd()
    create_job(
        {
            vf     = "fps=60,scale=-2:720",
            codec  = win_codec("h264", 20) .. " -c:a aac -ac 2 -b:a 320k",
            suffix = "720p_AVC"
        },
        {
            vf     = "fps=60,scale=-2:720",
            codec  = "-c:v h264_videotoolbox -q:v 60 -pix_fmt yuv420p -c:a aac -ac 2 -b:a 320k",
            suffix = "720p"
        }
    )
end

function convert_tiktok()
    create_job(
        {
            vf     = "crop=ih*(9/16):ih,scale=720:1280,setsar=1,fps=60",
            codec  = win_codec("h264", 23) .. " -c:a aac -b:a 320k",
            suffix = "TikTok"
        },
        {
            vf     = "crop=ih*(9/16):ih,scale=720:1280,setsar=1,fps=60",
            codec  = "-c:v h264_videotoolbox -q:v 60 -pix_fmt yuv420p -c:a aac -b:a 320k",
            suffix = "TikTok"
        }
    )
end

-- Same container/codec as source, audio loudness-normalized (EBU R128).
-- Single clip: video stream copied untouched. Multi-clip/concat can't stream-copy
-- (video passes through the concat filter), so it re-encodes with an encoder
-- matching the source codec.
function convert_normalized()
    local filename = mp.get_property("filename") or ""
    local src_ext = filename:match("%.([^%.]+)$")
    src_ext = src_ext and src_ext:lower() or "mp4"

    local audio_codec = src_ext == "webm"
        and "-c:a libopus -b:a 320k -ar 48000"
        or  "-c:a aac -b:a 320k -ar 48000"
    local loudnorm = "loudnorm=I=-16:TP=-1.5:LRA=11"

    local video_codec_win = "-c:v copy"
    local video_codec_mac = "-c:v copy"
    if #get_effective_clips() > 1 then
        local vfmt = mp.get_property("video-format") or ""
        if vfmt == "hevc" then
            video_codec_win = win_codec("hevc")
            video_codec_mac = "-c:v hevc_videotoolbox -q:v 60 -tag:v hvc1 -pix_fmt yuv420p"
        elseif vfmt == "av1" then
            video_codec_win = win_codec("av1_src")
            video_codec_mac = "-c:v hevc_videotoolbox -q:v 60 -tag:v hvc1 -pix_fmt yuv420p"
        else
            video_codec_win = win_codec("h264", 20)
            video_codec_mac = "-c:v h264_videotoolbox -q:v 60 -pix_fmt yuv420p"
        end
    end

    create_job(
        {
            af     = loudnorm,
            codec  = video_codec_win .. " " .. audio_codec,
            suffix = "NORM",
            ext    = src_ext
        },
        {
            af     = loudnorm,
            codec  = video_codec_mac .. " " .. audio_codec,
            suffix = "NORM",
            ext    = src_ext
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
        local clean_input  = bat_esc(input_path:gsub("/", "\\"))
        local clean_output = bat_esc(output_file:gsub("/", "\\"))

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
            '    echo SUCCESS: Saved as "' .. bat_esc(unique_name) .. '"\r\n' ..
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
mp.register_script_message("crop-add-clip", add_clip)
mp.register_script_message("crop-remove-last-clip", remove_last_clip)
mp.register_script_message("crop-clear-clips", clear_clips)
mp.register_script_message("crop-set-title", set_title)
mp.register_script_message("crop-convert", convert_original)
mp.register_script_message("crop-convert-hd", convert_hd)
mp.register_script_message("crop-convert-tiktok", convert_tiktok)
mp.register_script_message("crop-convert-mp3", convert_mp3)
mp.register_script_message("crop-convert-norm", convert_normalized)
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
        title = title:gsub('[\\/:*?"<>|&%%]', '_')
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
        -- yt-dlp -o is itself a %(field)s template, so % needs doubling twice
        local ytdl_output  = bat_esc(bat_esc(clean_output))
        clean_output = bat_esc(clean_output)

        local batch =
            "@echo off\r\n" ..
            "chcp 65001 >nul\r\n" ..
            "title yt-dlp Download (720p)\r\n" ..
            "echo.\r\n" ..
            'echo Video:  "' .. bat_esc(title) .. '"\r\n' ..
            "echo Range:  " .. duration_str .. "\r\n" ..
            'echo Output: "' .. clean_output .. '"\r\n' ..
            "echo.\r\n" ..
            "echo Starting Download...\r\n" ..
            "echo.\r\n" ..
            'yt-dlp -f "bestvideo[height<=720]+bestaudio/best[height<=720]/best" --merge-output-format mp4 --download-sections "' .. section_arg .. '" --force-keyframes-at-cuts -o "' .. ytdl_output .. '" "' .. bat_esc(input_path) .. '"\r\n' ..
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
