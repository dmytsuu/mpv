local mix_active = false

function toggle_mix()
    if mix_active then
        -- Clear the complex filter and explicitly re-select Track 1
        mp.set_property("lavfi-complex", "")
        mp.set_property("aid", "1")
        mp.osd_message("Audio Mix: OFF (Track 1 Only)")
        mix_active = false
    else
        -- Turn mixing on for tracks 1 and 2
        mp.set_property("lavfi-complex", "[aid1][aid2]amix=inputs=2[ao]")
        mp.osd_message("Audio Mix: ON (Tracks 1 & 2)")
        mix_active = true
    end
end

mp.add_key_binding(nil, "toggle_mix", toggle_mix)