-- scripts/delete_file.lua
local utils = require 'mp.utils'

function delete_current_file()
    local path = mp.get_property("path")
    
    if not path then 
        mp.osd_message("No file loaded", 2)
        return 
    end

    -- Handle absolute paths / standardizing separators
    if not (path:match("^/") or path:match("^%a:")) then
        path = utils.join_path(mp.get_property("working-directory"), path)
    end
    path = path:gsub("/", "\\")
    
    -- ESCAPE SINGLE QUOTES: Crucial for files like "Don't Look Up.mkv"
    -- In PowerShell, a single quote is escaped by doubling it (' -> '')
    local escaped_path = path:gsub("'", "''")

    -- === POWERSHELL COMMAND ===
    -- 1. Wait 0.5 seconds (gives mpv time to stop and release the file lock)
    -- 2. Send to Recycle Bin using VisualBasic (safest method)
    local ps_command = string.format(
        "Start-Sleep -Milliseconds 500; " ..
        "Add-Type -AssemblyName Microsoft.VisualBasic; " ..
        "[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile('%s', 'OnlyErrorDialogs', 'SendToRecycleBin')",
        escaped_path
    )

    -- === DETACHED EXECUTION ===
    -- 'detach = true' ensures this command finishes even if mpv closes immediately
    mp.command_native({
        name = "subprocess",
        args = {"powershell", "-NoProfile", "-WindowStyle", "Hidden", "-Command", ps_command},
        detach = true
    })

    -- Stop playback immediately
    mp.osd_message("♻ Recycled", 2)
    mp.command("stop")
end

mp.register_script_message("delete-file", delete_current_file)