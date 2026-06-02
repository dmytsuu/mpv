-- scripts/delete_file.lua
local utils = require 'mp.utils'

local platform = mp.get_property("platform") or ""
local is_windows = platform == "windows"

function delete_current_file()
    local path = mp.get_property("path")

    if not path then
        mp.osd_message("No file loaded", 2)
        return
    end

    if is_windows then
        if not (path:match("^/") or path:match("^%a:")) then
            path = utils.join_path(mp.get_property("working-directory"), path)
        end
        path = path:gsub("/", "\\")

        -- Single quotes doubled for PowerShell string escaping
        local escaped_path = path:gsub("'", "''")
        local ps_command =
            "Start-Sleep -Milliseconds 500; " ..
            "Add-Type -AssemblyName Microsoft.VisualBasic; " ..
            "[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile('" .. escaped_path .. "', 'OnlyErrorDialogs', 'SendToRecycleBin')"

        mp.command_native({
            name = "subprocess",
            args = {"powershell", "-NoProfile", "-WindowStyle", "Hidden", "-Command", ps_command},
            detach = true
        })

    else
        -- macOS: send to Trash via Finder (requires Automation permission on first use)
        if not path:match("^/") then
            path = utils.join_path(mp.get_property("working-directory"), path)
        end

        local escaped_path = path:gsub('"', '\\"')
        mp.command_native({
            name = "subprocess",
            args = {
                "osascript",
                "-e", "delay 0.5",
                "-e", 'tell application "Finder" to delete POSIX file "' .. escaped_path .. '"'
            },
            detach = true
        })
    end

    mp.osd_message("♻ Recycled", 2)
    mp.command("stop")
end

mp.register_script_message("delete-file", delete_current_file)
