-- scripts/embed_chapters.lua
-- 1. Fixes "Shifting" bug by ensuring a chapter exists at 0:00
-- 2. Fixes "File not found" bug by quoting paths correctly on restart

local utils = require 'mp.utils'
local msg = require 'mp.msg'

-- State: Keep chapters in memory
local current_chapters = {}

function on_file_loaded()
    current_chapters = mp.get_property_native("chapter-list", {})
end

function add_chapter(time_arg, title_arg)
    local time_pos = tonumber(time_arg) or mp.get_property_number("time-pos")
    if not time_pos then return end

    table.insert(current_chapters, {
        time = time_pos,
        title = title_arg or ("Mark " .. (#current_chapters + 1))
    })
    
    table.sort(current_chapters, function(a, b) return a.time < b.time end)
    
    mp.set_property_native("chapter-list", current_chapters)
    mp.osd_message("Label Added (Ready to Embed)", 2)
end

function remove_chapter()
    local time_pos = mp.get_property_number("time-pos")
    if not time_pos then return end
    if #current_chapters == 0 then return end

    local closest_idx = -1
    local min_diff = 10 

    for i, chapter in ipairs(current_chapters) do
        local diff = math.abs(chapter.time - time_pos)
        if diff < min_diff then
            min_diff = diff
            closest_idx = i
        end
    end

    if closest_idx ~= -1 then
        table.remove(current_chapters, closest_idx)
        mp.set_property_native("chapter-list", current_chapters)
        mp.osd_message("Label Removed (Ready to Embed)", 2)
    else
        mp.osd_message("No label nearby to remove", 2)
    end
end

function embed_chapters()
    local video_path = mp.get_property("path")
    local duration = mp.get_property_number("duration")
    
    if not video_path or not duration then return end
    
    -- === PREPARE CHAPTERS FOR EXPORT ===
    local export_chapters = {}
    -- Copy current chapters to a new list
    for _, c in ipairs(current_chapters) do
        table.insert(export_chapters, c)
    end
    
    -- Sort just in case
    table.sort(export_chapters, function(a, b) return a.time < b.time end)

    -- [CRITICAL FIX] If first chapter is not at 0.0, insert a "Start" chapter
    -- This prevents the player from shifting your mark to the beginning.
    if #export_chapters > 0 and export_chapters[1].time > 0.5 then
        table.insert(export_chapters, 1, {time = 0, title = "Start"})
    end
    -- ===================================

    -- 1. Create FFMETADATA file
    local meta_file = os.getenv("TEMP") .. "\\mpv_chapters_meta.txt"
    local file = io.open(meta_file, "w")
    if not file then
        mp.osd_message("Error: Cannot write temp metadata", 3)
        return
    end

    file:write(";FFMETADATA1\n")
    for i, chapter in ipairs(export_chapters) do
        local start_t = math.floor(chapter.time * 1000)
        local end_t = 0
        
        if export_chapters[i+1] then
            end_t = math.floor(export_chapters[i+1].time * 1000) - 1
        else
            end_t = math.floor(duration * 1000)
        end

        file:write("[CHAPTER]\n")
        file:write("TIMEBASE=1/1000\n")
        file:write("START=" .. start_t .. "\n")
        file:write("END=" .. end_t .. "\n")
        file:write("title=" .. (chapter.title or ("Chapter " .. i)) .. "\n")
    end
    file:close()

    -- 2. PowerShell Command (With space-in-filename fixes)
    local mpv_exe = "mpv" 
    
    local clean_path = video_path:gsub("/", "\\")
    local escaped_path = clean_path:gsub("'", "''") 
    local temp_video = clean_path .. ".temp.mp4"
    local escaped_temp = temp_video:gsub("'", "''")

    local ps_script = string.format(
        "Start-Sleep -Seconds 1; " ..
        "Write-Host 'Injecting Chapters...'; " ..
        "ffmpeg -y -v error -i '%s' -i '%s' -map_metadata 1 -map_chapters 1 -codec copy '%s'; " ..
        "if ($?) { " ..
            "Move-Item -Force '%s' '%s'; " ..
            "Write-Host 'Success! Reopening...'; " ..
            "Start-Process -FilePath '%s' -ArgumentList '\"%s\"'; " .. 
        "} else { " ..
            "Write-Host 'FFmpeg Failed!'; " ..
            "Read-Host 'Press Enter to exit'; " ..
        "}; " ..
        "Remove-Item '%s';",
        escaped_path, meta_file, escaped_temp, 
        escaped_temp, escaped_path, 
        mpv_exe, escaped_path, 
        meta_file
    )

    mp.osd_message("Embedding... MPV will restart.", 3)
    
    mp.command_native({
        name = "subprocess",
        args = {"powershell", "-NoProfile", "-Command", ps_script},
        detach = true
    })

    mp.add_timeout(0.5, function() mp.command("quit") end)
end

mp.register_event("file-loaded", on_file_loaded)
mp.register_script_message("add_chapter", add_chapter)
mp.register_script_message("remove_chapter", remove_chapter)
mp.register_script_message("embed_chapters", embed_chapters)