local utils = require 'mp.utils'
local msg = require 'mp.msg'

local subtitles = {}

local function format_time(seconds)
	local h = math.floor(seconds / 3600)
	local m = math.floor((seconds % 3600) / 60)
	local s = math.floor(seconds % 60)
	if h > 0 then
		return string.format('%d:%02d:%02d', h, m, s)
	else
		return string.format('%d:%02d', m, s)
	end
end

local function strip_ass(text)
	text = text:gsub('{[^}]*}', '')
	text = text:gsub('<[^>]+>', '')
	text = text:gsub('\\N', ' '):gsub('\\n', ' '):gsub('\\h', ' ')
	return text:match('^%s*(.-)%s*$')
end

local function parse_srt_time(str)
	local h, m, s, ms = str:match('(%d+):(%d+):(%d+)[,.](%d+)')
	if not h then return nil end
	return tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s) + tonumber(ms) / 1000
end

local function parse_srt(filepath)
	local file = io.open(filepath, 'r')
	if not file then return {} end
	local content = file:read('*all')
	file:close()

	-- normalize line endings
	content = content:gsub('\r\n', '\n'):gsub('\r', '\n')
	if not content:match('\n\n$') then content = content .. '\n\n' end

	local subs = {}
	for block in content:gmatch('(.-)\n\n') do
		local lines = {}
		for line in (block .. '\n'):gmatch('([^\n]*)\n') do
			lines[#lines + 1] = line
		end

		local time_line_idx = nil
		for i, line in ipairs(lines) do
			if line:find('-->') then
				time_line_idx = i
				break
			end
		end
		if not time_line_idx then goto continue end

		local start_time = parse_srt_time(lines[time_line_idx]:match('(.-)%s*%-%->'))
		if not start_time then goto continue end

		local text_parts = {}
		for i = time_line_idx + 1, #lines do
			if lines[i] ~= '' then
				text_parts[#text_parts + 1] = strip_ass(lines[i])
			end
		end
		local text = table.concat(text_parts, ' ')
		if text ~= '' then
			subs[#subs + 1] = { time = start_time, text = text }
		end
		::continue::
	end
	return subs
end

local function parse_ass(filepath)
	local file = io.open(filepath, 'r')
	if not file then return {} end

	local subs = {}
	local in_events = false
	local format_indices = {}

	for line in file:lines() do
		if line:match('^%[Events%]') then
			in_events = true
		elseif in_events then
			if line:match('^Format:') then
				local i = 0
				for field in line:sub(8):gmatch('[^,]+') do
					i = i + 1
					format_indices[field:match('^%s*(.-)%s*$')] = i
				end
			elseif line:match('^Dialogue:') then
				local fields = {}
				local rest = line:sub(10)
				local text_idx = format_indices['Text']
				if not text_idx then goto continue_ass end

				local i = 0
				local last_start = 1
				for pos = 1, #rest do
					if rest:sub(pos, pos) == ',' then
						i = i + 1
						if i == text_idx - 1 then
							for j = 1, i do
								local comma_pos = rest:find(',', last_start)
								if comma_pos then
									fields[j] = rest:sub(last_start, comma_pos - 1)
									last_start = comma_pos + 1
								end
							end
							fields[text_idx] = rest:sub(last_start)
							break
						end
					end
				end

				local start_str = format_indices['Start'] and fields[format_indices['Start']]
				local text = fields[text_idx]
				if not start_str or not text then goto continue_ass end

				local h, m, s, cs = start_str:match('(%d+):(%d+):(%d+)%.(%d+)')
				if not h then goto continue_ass end
				local start_time = tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s) + tonumber(cs) / 100

				text = strip_ass(text)
				if text ~= '' then
					subs[#subs + 1] = { time = start_time, text = text }
				end
				::continue_ass::
			elseif line:match('^%[') then
				in_events = false
			end
		end
	end
	file:close()

	table.sort(subs, function(a, b) return a.time < b.time end)
	return subs
end

local function load_sub_file(filepath)
	if not filepath or filepath == '' then return {} end
	local ext = filepath:match('%.([^%.]+)$')
	if ext then ext = ext:lower() end

	if ext == 'srt' then
		return parse_srt(filepath)
	elseif ext == 'ass' or ext == 'ssa' then
		return parse_ass(filepath)
	else
		-- try srt first, then ass
		local subs = parse_srt(filepath)
		if #subs == 0 then subs = parse_ass(filepath) end
		return subs
	end
end

local function find_current_index(pos)
	local idx = 1
	for i, sub in ipairs(subtitles) do
		if sub.time <= pos then
			idx = i
		else
			break
		end
	end
	return idx
end

local function refresh_subtitles()
	subtitles = {}

	-- try track-list for external sub file
	local track_list = mp.get_property_native('track-list', {})
	for _, track in ipairs(track_list) do
		if track.type == 'sub' and track.selected and track['external-filename'] then
			subtitles = load_sub_file(track['external-filename'])
			if #subtitles > 0 then
				msg.info('sub_navigator: loaded ' .. #subtitles .. ' subs from ' .. track['external-filename'])
				return
			end
		end
	end

	-- fallback: try sub-file property
	local sub_file = mp.get_property('sub-file')
	if sub_file and sub_file ~= '' then
		subtitles = load_sub_file(sub_file)
		if #subtitles > 0 then
			msg.info('sub_navigator: loaded ' .. #subtitles .. ' subs from sub-file property')
			return
		end
	end

	msg.info('sub_navigator: no external subtitle file found')
end

local function show_menu()
	if #subtitles == 0 then
		refresh_subtitles()
	end

	if #subtitles == 0 then
		mp.osd_message('Sub Navigator: no subtitles loaded', 2)
		return
	end

	local pos = mp.get_property_number('time-pos') or 0
	local current = find_current_index(pos)

	local window = 20
	local start_idx = math.max(1, current - window)
	local end_idx = math.min(#subtitles, current + window)

	local items = {}
	for i = start_idx, end_idx do
		local sub = subtitles[i]
		local title = sub.text
		if #title > 80 then title = title:sub(1, 77) .. '...' end
		items[#items + 1] = {
			title = title,
			hint = format_time(sub.time),
			value = string.format('no-osd seek %f absolute', sub.time),
			active = (i == current),
		}
	end

	local menu = {
		type = 'sub-navigator',
		title = string.format('Subtitles (%d/%d)', current, #subtitles),
		items = items,
		search_style = 'palette',
	}

	mp.commandv('script-message-to', 'uosc', 'open-menu', utils.format_json(menu))
end

mp.register_event('file-loaded', function()
	subtitles = {}
	refresh_subtitles()
end)

-- reload when subtitle track changes
mp.observe_property('current-tracks/sub/id', 'number', function()
	subtitles = {}
	-- small delay so mpv finalizes track selection
	mp.add_timeout(0.3, refresh_subtitles)
end)

mp.add_key_binding('g', 'sub-navigator-open', show_menu)
mp.register_script_message('sub-navigator-open', show_menu)
