-- scripts/play_at_end.lua

-- Simple logic: If at end, rewind. Otherwise, pause.
function smart_play_toggle()
    if mp.get_property_native("eof-reached") then
        mp.command("no-osd seek 0 absolute")
        mp.set_property("pause", "no")
    else
        mp.command("cycle pause")
    end
end

-- Bind Keys ONLY (No "watchers" or observers)
mp.add_key_binding("SPACE", "smart_play_key", smart_play_toggle)
mp.add_key_binding("MBTN_RIGHT", "smart_play_mouse", smart_play_toggle)