-- scripts/search_nav.lua
local utils = require 'mp.utils'
local msg = require 'mp.msg'

-- Змінна для кешування шляху (зберігається поки відкритий плеєр)
local cached_file_path = nil

-- Функція для конвертації часу
function parse_time(time_str)
    local h, m, s = time_str:match("(%d+):(%d+):(%d+)")
    if not h then
        m, s = time_str:match("(%d+):(%d+)")
        h = 0
    end
    
    if not m or not s then return nil end
    return (tonumber(h) * 3600) + (tonumber(m) * 60) + tonumber(s)
end

-- Відкриття діалогу Windows через PowerShell
function select_file_dialog()
    local ps_script = [[
    Add-Type -AssemblyName System.Windows.Forms;
    $f = New-Object System.Windows.Forms.OpenFileDialog;
    $f.Filter = "Text Files (*.txt)|*.txt|All Files (*.*)|*.*";
    $f.Title = "Оберіть файл з таймкодами";
    if ($f.ShowDialog() -eq 'OK') { Write-Host $f.FileName }
    ]]

    local cmd = {
        name = "subprocess",
        args = {"powershell", "-NoProfile", "-Command", ps_script},
        capture_stdout = true,
        playback_only = false
    }

    local res = mp.command_native(cmd)
    
    if res.status == 0 and res.stdout and res.stdout ~= "" then
        return res.stdout:match("^%s*(.-)%s*$") -- видаляємо зайві пробіли
    end
    
    return nil
end

-- Функція для побудови та показу меню
function show_menu_for_file(filepath)
    local f = io.open(filepath, "r")
    if not f then
        mp.osd_message("Не вдалося відкрити файл", 3)
        cached_file_path = nil -- Скидаємо кеш, якщо файл зник
        return
    end
    f:close()

    local menu_items = {}

    -- 1. Додаємо кнопку для зміни файлу найпершою
    table.insert(menu_items, {
        title = "📂 Змінити файл...",
        hint = "Натисніть, щоб обрати інший список",
        bold = true,
        italic = true,
        value = { "script-message", "reset-search-file" }
    })

    -- 2. Парсимо файл
    for line in io.lines(filepath) do
        local label, timestamp, context = line:match("(.*)%[(%d+:%d+:%d+)%](.*)")
        
        if not timestamp then
            label, timestamp, context = line:match("(.*)%[(%d+:%d+)%](.*)")
        end

        if timestamp then
            local seconds = parse_time(timestamp)
            if seconds then
                label = label or ""
                context = context or ""
                
                local clean_label = label:gsub("|", ""):gsub("%[.-%]", ""):match("^%s*(.-)%s*$")
                local clean_context = context:match("^%s*(.-)%s*$")
                
                local title = timestamp
                if clean_label and clean_label ~= "" then
                    title = title .. "  " .. clean_label
                end
                
                table.insert(menu_items, {
                    title = title,
                    hint = clean_context,
                    value = { "seek", seconds, "absolute" }
                })
            end
        end
    end

    if #menu_items == 1 then -- Тільки кнопка "Змінити файл"
        mp.osd_message("Таймкоди не знайдено", 3)
    end

    local menu_data = {
        title = "Результати (" .. utils.split_path(filepath) .. ")",
        items = menu_items
    }

    local json = utils.format_json(menu_data)
    
    mp.command_native({
        "script-message-to",
        "uosc",
        "open-menu",
        json
    })
end

-- Головна функція запуску
function main_handler()
    -- Якщо файл вже закешований, одразу показуємо меню
    if cached_file_path then
        show_menu_for_file(cached_file_path)
        return
    end

    -- Якщо ні — відкриваємо діалог
    local selected = select_file_dialog()
    if selected then
        cached_file_path = selected
        show_menu_for_file(cached_file_path)
    else
        mp.osd_message("Файл не обрано", 2)
    end
end

-- Функція для скидання кешу (викликається з меню)
function reset_cache()
    cached_file_path = nil
    main_handler() -- Одразу відкриваємо вибір нового файлу
end

-- Реєстрація команд
mp.register_script_message("open-search-results", main_handler)
mp.register_script_message("reset-search-file", reset_cache)