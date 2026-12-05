--[[
    Playlist Controller v2.5 - Единый источник истины для логики кликов
    GUI и WebRC (RPL2.1.html) делегируют всю логику в send_cmd().
]]

if not reaper.ImGui_CreateContext then
    reaper.ShowConsoleMsg('ERROR: Install ReaImGui via ReaPack\n')
    return
end

-- ==================== ЛОГГЕР ====================
-- Включить/выключить логи через константу:
local LOG_ENABLED = false
local function log(msg)
    if not LOG_ENABLED then return end
    reaper.ShowConsoleMsg(string.format("[%s] %s\n", os.date("%H:%M:%S"), msg))
end

-- ==================== ГЛОБАЛЬНЫЕ ПЕРЕМЕННЫЕ ====================
local ctx = nil
local clipper = nil
local playlists = {}
local playlist_names = {}
local current_playlist = 1
local current_region = 0          -- 0 = ничего не выбрано
local current_position = 0
local EXT = "REGIONPLAYLISTS"
local data_loaded = false
local regions_cache = {}
local regions_cache_valid = false
local big_font = nil
local button_font = nil
local font_size = 28
local button_font_size = 56
local scroll_to_region = true
local two_column_mode = true
local search_text = ""

-- Порог (px), после которого перемещение пальца по кнопке считается свайпом (прокруткой), а не кликом.
local SWIPE_SCROLL_THRESHOLD = 6
local swipe_accum = 0            -- накопленный вертикальный сдвиг текущего жеста
local swipe_scroll_active = false -- жест признан свайпом (клик подавляем)

-- ==================== КЭШ РЕГИОНОВ ====================

function rebuild_regions_cache()
    regions_cache = {}
    regions_cache_valid = true
    local i = 0
    while i < 200 do
        local ret, isrgn = reaper.EnumProjectMarkers(i)
        if not ret then break end
        if isrgn then
            local _, _, pos, endpos, name, idx = reaper.EnumProjectMarkers(i)
            if name then
                name = name:gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", "")
            end
            local clean_name = name or "Region " .. idx
            regions_cache[idx] = {
                id = idx,
                name = clean_name,
                start = pos,
                end_pos = endpos,
                duration = endpos - pos
            }
        end
        i = i + 1
    end
end

function get_region_by_id(id)
    if not regions_cache_valid then rebuild_regions_cache() end
    return regions_cache[id]
end

function clean_name(name)
    if not name then return "Region" end
    name = name:gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return "Region" end
    return name
end

function get_playlist_total_time(pl)
    if not pl or not pl.items then return 0 end
    local total = 0
    for _, item in ipairs(pl.items) do
        if not item.broken then
            local region = get_region_by_id(item.regionId)
            if region then total = total + region.duration end
        end
    end
    return total
end

function fmt_time(sec)
    if sec < 0 then sec = 0 end
    local m = math.floor(sec / 60)
    local s = math.floor(sec % 60)
    return string.format("%d:%02d", m, s)
end

-- ==================== ХЕЛПЕРЫ ТРАНСПОРТА ====================

-- Идёт воспроизведение или запись? (единая точка проверки состояния)
function is_playing_state(play_state)
    if play_state == nil then play_state = reaper.GetPlayState() end
    return (play_state & 1 == 1) or (play_state & 4 == 4)
end

-- Записать статус транспорта в ExtState для WebRC
function set_playback_status(play_state)
    if play_state == nil then play_state = reaper.GetPlayState() end
    reaper.SetExtState(EXT, "PLAYBACK_STATUS", tostring(play_state), false)
end

-- ==================== ФУНКЦИИ ПЛЕЙЛИСТОВ ====================

function make_combo_string(list)
    if not list or #list == 0 then return "No playlists\0" end
    return table.concat(list, "\0") .. "\0"
end

function parse_playlist(str)
    local first = str:find(",")
    if not first then return { name = str, items = {} } end
    local name = clean_name(str:sub(1, first - 1))
    local itemsPart = str:sub(first + 1)
    local items = {}
    if itemsPart and itemsPart ~= "" then
        for token in itemsPart:gmatch("[^,]+") do
            local parts = {}
            for p in token:gmatch("[^|]+") do table.insert(parts, p) end
            local rid = tonumber(parts[1])
            if rid then
                table.insert(items, {
                    regionId = rid,
                    autoPlay = (parts[2] == "1"),
                    broken = false
                })
            end
        end
    end
    return { name = name, items = items }
end

function load_playlists()
    playlists = {}
    playlist_names = {}
    local ok, countStr = reaper.GetProjExtState(0, "REGIONPLAYLISTS", "PLAYLIST_COUNT")
    local count = tonumber(countStr) or 0
    if count == 0 then
        playlist_names = {"No playlists"}
        log("Playlists not found")
        return
    end
    for i = 1, count do
        local ok, data = reaper.GetProjExtState(0, "REGIONPLAYLISTS", "PLAYLIST_" .. i)
        if data and data ~= "" then
            local pl = parse_playlist(data)
            pl.id = i
            playlists[i] = pl
            playlist_names[i] = string.format("%d: %s", i, pl.name)
        end
    end
    if #playlist_names == 0 then
        playlist_names = {"No playlists"}
        log("Failed to load playlists")
        return
    end
    log(string.format("Loaded %d playlists", #playlists))
    
    local cur = reaper.GetProjExtState(0, "REGIONPLAYLISTS", "CURRENT_PLAYLIST_ID")
    if cur == "" then cur = reaper.GetExtState(EXT, "CURRENT_PLAYLIST_ID") end
    if cur ~= "" then current_playlist = tonumber(cur) or 1 end
    if current_playlist > #playlists then current_playlist = 1 end
    
    reaper.SetExtState(EXT, "CURRENT_PLAYLIST_ID", tostring(current_playlist), false)
    
    local reg = reaper.GetExtState(EXT, "CURRENT_REGION_ID")
    if reg ~= "" then current_region = tonumber(reg) or 0 end
    if current_region == 0 and playlists[current_playlist] then
        for _, item in ipairs(playlists[current_playlist].items) do
            if not item.broken then
                local region = get_region_by_id(item.regionId)
                if region then
                    current_region = item.regionId
                    reaper.SetExtState(EXT, "CURRENT_REGION_ID", tostring(current_region), false)
                    reaper.SetEditCurPos2(0, region.start, true, true)
                    break
                end
            end
        end
    end
    log(string.format("Current playlist: %d, current region: %d", current_playlist, current_region))
end

function save_playlists()
    reaper.SetProjExtState(0, "REGIONPLAYLISTS", "PLAYLIST_COUNT", tostring(#playlists))
    for i, pl in ipairs(playlists) do
        local itemsStr = {}
        for _, item in ipairs(pl.items) do
            table.insert(itemsStr, string.format("%d|%d", item.regionId, item.autoPlay and 1 or 0))
        end
        local data = pl.name .. "," .. table.concat(itemsStr, ",")
        reaper.SetProjExtState(0, "REGIONPLAYLISTS", "PLAYLIST_" .. i, data)
    end
    if current_playlist then
        reaper.SetProjExtState(0, "REGIONPLAYLISTS", "CURRENT_PLAYLIST_ID", tostring(current_playlist))
        reaper.SetExtState(EXT, "CURRENT_PLAYLIST_ID", tostring(current_playlist), false)
    end
    -- Не сохраняем проект на каждый клик: плейлисты живут в ProjExtState (сохранится с проектом).
    -- Флаг notify применяется отдельно для внутренних сохранений.
    reaper.SetExtState(EXT, "PLAYLISTS_CHANGED", "1", false)
    log("Playlists saved to project")
end

function update_all_playlist()
    local all_pl = nil
    local all_index = 0
    for i, pl in ipairs(playlists) do
        if pl.name == "ALL" then
            all_pl = pl
            all_index = i
            break
        end
    end
    
    if not all_pl then
        all_pl = { id = #playlists + 1, name = "ALL", items = {} }
        table.insert(playlists, all_pl)
        all_index = #playlists
        playlist_names[all_index] = string.format("%d: %s", all_index, "ALL")
        log("Playlist ALL created")
    end
    
    local region_ids = {}
    for id, _ in pairs(regions_cache) do
        region_ids[id] = true
    end
    
    local existing_ids = {}
    for _, item in ipairs(all_pl.items) do
        existing_ids[item.regionId] = true
    end
    
    local added_count = 0
    for id, _ in pairs(region_ids) do
        if not existing_ids[id] then
            table.insert(all_pl.items, {
                regionId = id,
                autoPlay = false,
                broken = false
            })
            added_count = added_count + 1
        end
    end
    
    if added_count > 0 then
        log(string.format("Added %d new regions to ALL playlist", added_count))
        save_playlists()
    end
end

-- ==================== ОБРАБОТКА КОМАНД ИЗ WEBRC ====================

function process_web_commands()
    local cmd_play = reaper.GetExtState(EXT, "PLAY")
    if cmd_play ~= "" then
        reaper.DeleteExtState(EXT, "PLAY", false)
        send_cmd("PLAY")
        log("[WEBRC] PLAY command processed")
    end
    
    local cmd_stop = reaper.GetExtState(EXT, "STOP")
    if cmd_stop ~= "" then
        reaper.DeleteExtState(EXT, "STOP", false)
        send_cmd("STOP")
        log("[WEBRC] STOP command processed")
    end
    
    local cmd_pause = reaper.GetExtState(EXT, "PAUSE")
    if cmd_pause ~= "" then
        reaper.DeleteExtState(EXT, "PAUSE", false)
        send_cmd("PAUSE")
        log("[WEBRC] PAUSE command processed")
    end
    
    local cmd_next = reaper.GetExtState(EXT, "NEXT")
    if cmd_next ~= "" then
        reaper.DeleteExtState(EXT, "NEXT", false)
        send_cmd("NEXT")
        log("[WEBRC] NEXT command processed")
    end
    
    local cmd_prev = reaper.GetExtState(EXT, "PREV")
    if cmd_prev ~= "" then
        reaper.DeleteExtState(EXT, "PREV", false)
        send_cmd("PREV")
        log("[WEBRC] PREV command processed")
    end
    
    local cmd_jump = reaper.GetExtState(EXT, "JUMP_TO")
    if cmd_jump ~= "" then
        local region_id = tonumber(cmd_jump)
        reaper.DeleteExtState(EXT, "JUMP_TO", false)
        if region_id then
            send_cmd("JUMP_TO", region_id)
            log("[WEBRC] JUMP_TO command processed: " .. region_id)
        end
    end
    
    local cmd_select = reaper.GetExtState(EXT, "SELECT_PLAYLIST")
    if cmd_select ~= "" then
        local pl_id = tonumber(cmd_select)
        reaper.DeleteExtState(EXT, "SELECT_PLAYLIST", false)
        if pl_id and playlists[pl_id] then
            send_cmd("SELECT", pl_id)
            log("[WEBRC] SELECT_PLAYLIST command processed: " .. pl_id)
        end
    end
    
    local cmd_refresh = reaper.GetExtState(EXT, "REFRESH_REGIONS")
    if cmd_refresh ~= "" then
        reaper.DeleteExtState(EXT, "REFRESH_REGIONS", false)
        data_loaded = false
        regions_cache_valid = false
        scroll_to_region = true
        rebuild_regions_cache()
        load_playlists()
        update_all_playlist()
        log("[WEBRC] REFRESH command processed")
    end
    
    local cmd_seek = reaper.GetExtState(EXT, "SEEK_TO")
    if cmd_seek ~= "" then
        local pos = tonumber(cmd_seek)
        reaper.DeleteExtState(EXT, "SEEK_TO", false)
        if pos then
            reaper.OnStopButton()
            reaper.SetEditCurPos2(0, pos, true, true)
            log("[WEBRC] SEEK_TO command processed: " .. pos)
        end
    end
end

-- ==================== НАВИГАЦИЯ ПО ПЛЕЙЛИСТУ ====================

-- Возвращает список индексов элементов текущего плейлиста, пропуская битые
-- (регион отсутствует в кэше). Единая точка правды для NEXT/PREV/AUTO.
function get_valid_indices(pl)
    local valid = {}
    if not pl or not pl.items then return valid end
    for i, item in ipairs(pl.items) do
        local region = get_region_by_id(item.regionId)
        if region then
            item.broken = false
            table.insert(valid, i)
        else
            item.broken = true
        end
    end
    return valid
end

-- Индекс элемента в pl.items по id региона (0 — не найден)
function playlist_index_of(pl, region_id)
    if not pl or not pl.items or not region_id then return 0 end
    for i, item in ipairs(pl.items) do
        if item.regionId == region_id then return i end
    end
    return 0
end

-- Перейти на регион: остановить транспорт, выбрать текущий регион,
-- установить курсор в начало. Не запускает воспроизведение.
function activate_region(region_id)
    local region = get_region_by_id(region_id)
    if not region then return false end
    reaper.OnStopButton()
    current_region = region_id
    reaper.SetExtState(EXT, "CURRENT_REGION_ID", tostring(region_id), false)
    reaper.SetEditCurPos2(0, region.start, true, true)
    scroll_to_region = true
    return true
end

-- Активировать первый валидный элемент плейлиста (без воспроизведения)
function activate_first(pl)
    local valid = get_valid_indices(pl)
    if #valid == 0 then return false end
    return activate_region(pl.items[valid[1]].regionId)
end

-- ==================== ОСНОВНАЯ ЛОГИКА ВОСПРОИЗВЕДЕНИЯ ====================

function send_cmd(cmd, param)
    if cmd == "PLAY" then
        -- Если ничего не выбрано / регион невалиден — только активация первого (без воспроизведения)
        if current_region == 0 or not get_region_by_id(current_region) then
            if activate_first(playlists[current_playlist]) then
                log(string.format("[PLAY] Activated region %d (no playback)", current_region))
            end
            return
        end

        -- Регион выбран → воспроизведение с его начала
        local region = get_region_by_id(current_region)
        if region then
            reaper.SetEditCurPos2(0, region.start, true, true)
            reaper.OnPlayButton()
            set_playback_status(1)
            log(string.format("[PLAY] Started playback from region %d", current_region))
        else
            log("[PLAY] Region not found")
        end

    elseif cmd == "STOP" then
        reaper.OnStopButton()
        if current_region and current_region ~= 0 then
            local region = get_region_by_id(current_region)
            if region then
                reaper.SetEditCurPos2(0, region.start, true, true)
                log(string.format("[STOP] Cursor moved to region %d", current_region))
            end
        end
        set_playback_status(0)

    elseif cmd == "PAUSE" then
        reaper.OnPauseButton()
        set_playback_status()
        log("[PAUSE] Playback paused")

    elseif cmd == "NEXT" or cmd == "PREV" then
        local pl = playlists[current_playlist]
        local valid = get_valid_indices(pl)
        if #valid == 0 then
            log("[" .. cmd .. "] No valid region")
            return
        end
        -- Позиция текущего региона в списке валидных (или -1, если текущий не выбран/broken)
        local pos = -1
        for vi, idx in ipairs(valid) do
            if pl.items[idx].regionId == current_region then
                pos = vi
                break
            end
        end
        local target_pos
        if cmd == "NEXT" then
            target_pos = (pos == -1) and 1 or (pos + 1)
        else
            target_pos = (pos == -1) and #valid or (pos - 1)
        end
        -- Зацикливание по краям списка (как в автопереходе)
        if target_pos > #valid then target_pos = 1 end
        if target_pos < 1 then target_pos = #valid end
        if target_pos == pos then return end -- единственный регион
        activate_region(pl.items[valid[target_pos]].regionId)
        log(string.format("[%s] Switched to region %d (activated)", cmd, current_region))

    elseif cmd == "JUMP_TO" and param then
        cmd_jump_to(tonumber(param))

    elseif cmd == "SELECT" and param then
        cmd_select(tonumber(param))

    elseif cmd == "REFRESH" then
        cmd_refresh()
    end
end

-- JUMP_TO: клик по элементу плейлиста (единая логика для GUI и WebRC)
function cmd_jump_to(new_region)
    local region = get_region_by_id(new_region)
    if not region then
        log(string.format("[JUMP] Region %d not found", new_region))
        return
    end

    local is_playing = is_playing_state()

    -- ЕДИНАЯ ЛОГИКА ДЛЯ GUI И ВЕБ-ИНТЕРФЕЙСА:
    -- 1. Если ничего не выбрано → клик на регион → РЕГИОН СТАНОВИТСЯ АКТИВНЫМ (НЕ воспроизводится)
    -- 2. Если клик на активный регион (не играет) → запуск воспроизведения
    -- 3. Если воспроизведение идёт → клик на этот же регион → пауза
    -- 4. Если на паузе → клик на этот же регион → возобновление
    -- 5. Если клик на другой регион → остановка → переход (активация, НЕ воспроизведение)

    if current_region == 0 then
        -- Случай 1: Ничего не выбрано → просто активация
        activate_region(new_region)
        log(string.format("[JUMP] Region %d activated (no playback)", new_region))

    elseif current_region == new_region and not is_playing then
        -- Случай 2: Клик на активный регион (не играет) → воспроизведение
        reaper.SetEditCurPos2(0, region.start, true, true)
        reaper.OnPlayButton()
        log(string.format("[JUMP] Started playback on region %d", new_region))

    elseif current_region == new_region and is_playing then
        -- Случай 3: Клик на текущий регион (воспроизведение идёт) → пауза
        reaper.OnPauseButton()
        log(string.format("[JUMP] Paused region %d", new_region))

    else
        -- Случай 5: Клик на ДРУГОЙ регион → остановка → переход (активация, НЕ воспроизведение)
        activate_region(new_region)
        log(string.format("[JUMP] Switched to region %d (activated, no playback)", new_region))
    end

    set_playback_status()
end

-- SELECT: переключение плейлиста (стоп + активация первого валидного региона)
function cmd_select(id)
    if not (id and playlists[id]) then return end
    current_playlist = id
    current_region = 0  -- Сбрасываем выбор региона при смене плейлиста
    reaper.SetExtState(EXT, "CURRENT_REGION_ID", "0", false)
    reaper.SetProjExtState(0, "REGIONPLAYLISTS", "CURRENT_PLAYLIST_ID", tostring(id))
    reaper.SetExtState(EXT, "CURRENT_PLAYLIST_ID", tostring(id), false)
    scroll_to_region = true
    reaper.OnStopButton()

    -- Активируем первый валидный регион (без воспроизведения)
    if activate_first(playlists[id]) then
        log(string.format("[SELECT] Activated region %d in playlist '%s' (no playback)", current_region, playlists[id].name))
    end
    log(string.format("[SELECT] Selected playlist '%s' (ID %d)", playlists[id].name, id))
end

-- REFRESH: перечитать регионы и плейлисты из проекта, сохранив текущее состояние
function cmd_refresh()
    local saved_playlist = current_playlist
    local saved_region = current_region
    log(string.format("[REFRESH] Saving: playlist %d, region %d", saved_playlist, saved_region))

    regions_cache_valid = false
    rebuild_regions_cache()
    load_playlists()
    update_all_playlist()
    save_playlists()
    reaper.Main_OnCommand(40026, 0)
    reaper.SetExtState(EXT, "PLAYLISTS_CHANGED", "1", false)

    if saved_playlist and playlists[saved_playlist] then
        current_playlist = saved_playlist
        log(string.format("[REFRESH] Restored playlist %d", saved_playlist))
    elseif #playlists > 0 then
        current_playlist = 1
        log("[REFRESH] Switched to first playlist")
    end

    -- Восстанавливаем текущий регион, если он ещё есть в плейлисте
    if saved_region and saved_region ~= 0 then
        local pl = playlists[current_playlist]
        if pl and pl.items then
            if playlist_index_of(pl, saved_region) > 0 then
                current_region = saved_region
                reaper.SetExtState(EXT, "CURRENT_REGION_ID", tostring(saved_region), false)
                local region = get_region_by_id(saved_region)
                if region then
                    reaper.SetEditCurPos2(0, region.start, true, true)
                end
                log(string.format("[REFRESH] Restored region %d", saved_region))
            else
                local valid = get_valid_indices(pl)
                if #valid > 0 then
                    current_region = pl.items[valid[1]].regionId
                    reaper.SetExtState(EXT, "CURRENT_REGION_ID", tostring(current_region), false)
                    reaper.SetEditCurPos2(0, get_region_by_id(current_region).start, true, true)
                    log(string.format("[REFRESH] Region %d not found, switched to %d", saved_region, current_region))
                end
            end
        end
    end

    data_loaded = true
    scroll_to_region = true
    log("[REFRESH] Completed")
end

-- ==================== ОБНОВЛЕНИЕ СОСТОЯНИЯ ====================

function update_current_region()
    local pl = playlists[current_playlist]
    if not pl or not pl.items then return end
    local play_state = reaper.GetPlayState()
    local is_playing = is_playing_state(play_state)
    
    set_playback_status(play_state)
    
    if not is_playing then
        local reg = reaper.GetExtState(EXT, "CURRENT_REGION_ID")
        if reg ~= "" then
            local new_id = tonumber(reg) or 0
            if new_id ~= current_region and new_id ~= 0 then
                current_region = new_id
                scroll_to_region = true
            end
        end
        return
    end
    current_position = reaper.GetPlayPosition()
    local found = false
    for _, item in ipairs(pl.items) do
        if not item.broken then
            local region = get_region_by_id(item.regionId)
            if region then
                local tolerance = 0.05
                if current_position >= region.start - tolerance and current_position <= region.end_pos + tolerance then
                    if current_region ~= item.regionId then
                        current_region = item.regionId
                        reaper.SetExtState(EXT, "CURRENT_REGION_ID", tostring(current_region), false)
                        scroll_to_region = true
                    end
                    found = true
                    break
                end
            end
        end
    end
    if not found then
        local reg = reaper.GetExtState(EXT, "CURRENT_REGION_ID")
        if reg ~= "" then
            local new_id = tonumber(reg) or 0
            if new_id ~= current_region and new_id ~= 0 then
                current_region = new_id
                scroll_to_region = true
            end
        end
    end
end

-- ==================== АВТОМАТИЧЕСКИЙ ПЕРЕХОД ====================

function check_auto_advance()
    local pl = playlists[current_playlist]
    if not pl or not pl.items then return end
    local play_state = reaper.GetPlayState()
    local is_playing = is_playing_state(play_state)
    if not is_playing then return end
    if not current_region then return end
    local region = get_region_by_id(current_region)
    if not region then return end
    local current_pos = reaper.GetPlayPosition()
    
    if current_pos >= region.end_pos - 0.1 then
        -- Ищем следующий валидный элемент после текущего, пропуская битые
        local valid = get_valid_indices(pl)
        local pos = -1
        for vi, idx in ipairs(valid) do
            if pl.items[idx].regionId == current_region then
                pos = vi
                break
            end
        end
        if pos == -1 or pos >= #valid then
            reaper.OnStopButton()
            log("[AUTO] No next region")
            return
        end

        local next_item = pl.items[valid[pos + 1]]
        activate_region(next_item.regionId)
        if next_item.autoPlay then
            reaper.OnPlayButton()
            log(string.format("[AUTO] Auto-advance to region %d [play]", current_region))
        else
            log(string.format("[AUTO] Auto-advance to region %d [stop]", current_region))
        end
    end
end

-- ============================================================
-- ФУНКЦИЯ ДЛЯ ОБРАБОТКИ КНОПОК
-- ============================================================

function touch_safe_button(label, width, height, bg_color, text_color)
    if bg_color then
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(), bg_color)
    end
    if text_color then
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), text_color)
    end

    reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_ButtonTextAlign(), 0.5, 0.5)

    local pressed = reaper.ImGui_Button(ctx, label, width or -1, height or 0)

    reaper.ImGui_PopStyleVar(ctx)
    if bg_color then reaper.ImGui_PopStyleColor(ctx) end
    if text_color then reaper.ImGui_PopStyleColor(ctx) end

    -- Свайп-прокрутка обрабатывается один раз за кадр в draw_right_column,
    -- а не в каждой кнопке (иначе несколько кнопок дёргают scroll одновременно).
    if swipe_scroll_active then
        return false
    end

    return pressed
end

-- ============================================================
-- ВЕКТОРНЫЕ ПИКТОГРАММЫ ДЛЯ КНОПОК ТРАНСПОРТА
-- Рисуются через ImGui DrawList (абсолютные экранные координаты)
-- ============================================================

function draw_transport_icon(dl, icon, rx, ry, rw, rh, col)
    local cx = rx + rw / 2
    local cy = ry + rh / 2
    local s = math.min(rw, rh) * 0.45

    if icon == "play" then
        -- Треугольник вправо
        reaper.ImGui_DrawList_AddTriangleFilled(dl,
            cx - s*0.35, cy - s*0.5,
            cx - s*0.35, cy + s*0.5,
            cx + s*0.55, cy,
            col)

    elseif icon == "pause" then
        -- Два вертикальных бара
        local bw = s * 0.28
        local bh = s * 0.9
        local gap = s * 0.2
        reaper.ImGui_DrawList_AddRectFilled(dl,
            cx - gap - bw, cy - bh/2,
            cx - gap,       cy + bh/2,
            col)
        reaper.ImGui_DrawList_AddRectFilled(dl,
            cx + gap,       cy - bh/2,
            cx + gap + bw,  cy + bh/2,
            col)

    elseif icon == "stop" then
        -- Квадрат
        local ss = s * 0.7
        reaper.ImGui_DrawList_AddRectFilled(dl,
            cx - ss/2, cy - ss/2,
            cx + ss/2, cy + ss/2,
            col)

    elseif icon == "prev" then
        -- Вертикальный бар слева + треугольник влево (вершина у бара)
        local bw = s * 0.2
        local bh = s * 0.8
        reaper.ImGui_DrawList_AddRectFilled(dl,
            cx - s*0.55, cy - bh/2,
            cx - s*0.55 + bw, cy + bh/2,
            col)
        reaper.ImGui_DrawList_AddTriangleFilled(dl,
            cx - s*0.35, cy,
            cx + s*0.55, cy - s*0.45,
            cx + s*0.55, cy + s*0.45,
            col)

    elseif icon == "next" then
        -- Треугольник вправо + вертикальный бар справа
        reaper.ImGui_DrawList_AddTriangleFilled(dl,
            cx - s*0.55, cy - s*0.45,
            cx - s*0.55, cy + s*0.45,
            cx + s*0.25, cy,
            col)
        local bw = s * 0.2
        local bh = s * 0.8
        reaper.ImGui_DrawList_AddRectFilled(dl,
            cx + s*0.55 - bw, cy - bh/2,
            cx + s*0.55, cy + bh/2,
            col)
    end
end

-- ==================== GUI – КОЛОНКИ ДЛЯ ПРОИГРЫВАТЕЛЯ ====================

function draw_left_column(pl, play_state, is_playing)
    local avail_w, _ = reaper.ImGui_GetContentRegionAvail(ctx)
    if avail_w < 20 then avail_w = 200 end
    
    local btn_h = 48
    local big_btn_h = btn_h * 3
    
    if touch_safe_button(two_column_mode and "[2]" or "[1]", 50, btn_h) then
        two_column_mode = not two_column_mode
    end
    reaper.ImGui_SameLine(ctx)
    
    local combo_w = avail_w - 110
    if combo_w < 50 then combo_w = 50 end
    
    local combo_str = make_combo_string(playlist_names)
    local current_idx = current_playlist - 1
    if current_idx < 0 then current_idx = 0 end
    if current_idx >= #playlist_names then current_idx = #playlist_names - 1 end
    
    reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_FramePadding(), 8, 4)
    local changed, new_idx = reaper.ImGui_Combo(ctx, '##pl_sel', current_idx, combo_str)
    reaper.ImGui_PopStyleVar(ctx)
    if changed then
        current_playlist = new_idx + 1
        send_cmd("SELECT", current_playlist)
    end
    reaper.ImGui_SameLine(ctx)
    if touch_safe_button('R', 40, btn_h) then send_cmd("REFRESH") end
    
    reaper.ImGui_Dummy(ctx, 0, 8)
    
    if reaper.ImGui_BeginTable(ctx, "##transport_table", 5, reaper.ImGui_TableFlags_SizingStretchSame()) then
        reaper.ImGui_TableSetupColumn(ctx, "prev", reaper.ImGui_TableColumnFlags_WidthStretch(), 1.0)
        reaper.ImGui_TableSetupColumn(ctx, "play", reaper.ImGui_TableColumnFlags_WidthStretch(), 1.5)
        reaper.ImGui_TableSetupColumn(ctx, "stop", reaper.ImGui_TableColumnFlags_WidthStretch(), 1.5)
        reaper.ImGui_TableSetupColumn(ctx, "pause", reaper.ImGui_TableColumnFlags_WidthStretch(), 1.0)
        reaper.ImGui_TableSetupColumn(ctx, "next", reaper.ImGui_TableColumnFlags_WidthStretch(), 1.0)
        
        reaper.ImGui_TableNextRow(ctx, reaper.ImGui_TableRowFlags_None(), big_btn_h)
        
        if button_font then
            reaper.ImGui_PushFont(ctx, button_font, button_font_size)
        end
        
        -- PREV
        reaper.ImGui_TableNextColumn(ctx)
        reaper.ImGui_PushID(ctx, "prev_btn")
        if touch_safe_button('##prev', -1, big_btn_h, 0x555555FF, 0xFFFFFFFF) then
            send_cmd("PREV")
        end
        local dl = reaper.ImGui_GetWindowDrawList(ctx)
        if dl then
            local bx0, by0 = reaper.ImGui_GetItemRectMin(ctx)
            local bx1, by1 = reaper.ImGui_GetItemRectMax(ctx)
            draw_transport_icon(dl, "prev", bx0, by0, bx1 - bx0, by1 - by0, 0xFFFFFFFF)
        end
        reaper.ImGui_PopID(ctx)
        
        -- PLAY
        reaper.ImGui_TableNextColumn(ctx)
        reaper.ImGui_PushID(ctx, "play_btn")
        local bg = is_playing and 0x44AA44FF or 0x22AA22FF
        if touch_safe_button('##play', -1, big_btn_h, bg, 0xFFFFFFFF) then
            if is_playing then send_cmd("PAUSE") else send_cmd("PLAY") end
        end
        local dl = reaper.ImGui_GetWindowDrawList(ctx)
        if dl then
            local bx0, by0 = reaper.ImGui_GetItemRectMin(ctx)
            local bx1, by1 = reaper.ImGui_GetItemRectMax(ctx)
            draw_transport_icon(dl, is_playing and "pause" or "play", bx0, by0, bx1 - bx0, by1 - by0, 0xFFFFFFFF)
        end
        reaper.ImGui_PopID(ctx)
        
        -- STOP
        reaper.ImGui_TableNextColumn(ctx)
        reaper.ImGui_PushID(ctx, "stop_btn")
        if touch_safe_button('##stop', -1, big_btn_h, 0x555555FF, 0xFFFFFFFF) then
            send_cmd("STOP")
        end
        local dl = reaper.ImGui_GetWindowDrawList(ctx)
        if dl then
            local bx0, by0 = reaper.ImGui_GetItemRectMin(ctx)
            local bx1, by1 = reaper.ImGui_GetItemRectMax(ctx)
            draw_transport_icon(dl, "stop", bx0, by0, bx1 - bx0, by1 - by0, 0xFFFFFFFF)
        end
        reaper.ImGui_PopID(ctx)
        
        -- PAUSE
        reaper.ImGui_TableNextColumn(ctx)
        reaper.ImGui_PushID(ctx, "pause_btn")
        if touch_safe_button('##pause', -1, big_btn_h, 0x555555FF, 0xFFFFFFFF) then
            send_cmd("PAUSE")
        end
        local dl = reaper.ImGui_GetWindowDrawList(ctx)
        if dl then
            local bx0, by0 = reaper.ImGui_GetItemRectMin(ctx)
            local bx1, by1 = reaper.ImGui_GetItemRectMax(ctx)
            draw_transport_icon(dl, "pause", bx0, by0, bx1 - bx0, by1 - by0, 0xFFFFFFFF)
        end
        reaper.ImGui_PopID(ctx)
        
        -- NEXT
        reaper.ImGui_TableNextColumn(ctx)
        reaper.ImGui_PushID(ctx, "next_btn")
        if touch_safe_button('##next', -1, big_btn_h, 0x555555FF, 0xFFFFFFFF) then
            send_cmd("NEXT")
        end
        local dl = reaper.ImGui_GetWindowDrawList(ctx)
        if dl then
            local bx0, by0 = reaper.ImGui_GetItemRectMin(ctx)
            local bx1, by1 = reaper.ImGui_GetItemRectMax(ctx)
            draw_transport_icon(dl, "next", bx0, by0, bx1 - bx0, by1 - by0, 0xFFFFFFFF)
        end
        reaper.ImGui_PopID(ctx)
        
        if button_font then
            reaper.ImGui_PopFont(ctx)
        end
        
        reaper.ImGui_EndTable(ctx)
    end
    
    reaper.ImGui_Dummy(ctx, 0, 8)
    
    local state_text = ''
    local color = 0x888888FF
    if play_state & 1 == 1 then state_text = '▶ Playing'; color = 0x44CC44FF end
    if play_state & 2 == 2 then state_text = '⏸ Paused'; color = 0xFFAA00FF end
    if play_state & 4 == 4 then state_text = '⏹ Stopped'; color = 0xFF4444FF end
    if play_state == 0 then state_text = '⏹ Stopped'; color = 0x888888FF end
    
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), color)
    reaper.ImGui_Text(ctx, state_text)
    reaper.ImGui_PopStyleColor(ctx)
    
    reaper.ImGui_Separator(ctx)
    
    if pl and pl.items and #pl.items > 0 then
        local current_idx = 0
        for i, item in ipairs(pl.items) do
            if item.regionId == current_region then
                current_idx = i
                break
            end
        end
        local region = get_region_by_id(current_region)
        if region and region.duration > 0 then
            local region_progress = 0
            current_position = reaper.GetPlayPosition()
            if is_playing and current_position >= region.start and current_position <= region.end_pos then
                region_progress = (current_position - region.start) / region.duration
            elseif current_position > region.end_pos then
                region_progress = 1
            end
            local region_name = clean_name(region.name)
            local total_time = get_playlist_total_time(pl)
            local current_time = 0
            if is_playing and current_position >= region.start then
                current_time = math.min(current_position - region.start, region.duration)
            end
            
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), 0xFFFFFFFF)
            reaper.ImGui_Text(ctx, string.format(' %s [%d/%d]', region_name, current_idx, #pl.items))
            reaper.ImGui_PopStyleColor(ctx)
            
            reaper.ImGui_ProgressBar(ctx, region_progress, avail_w - 10, 40)
            
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), 0xFFFFFFFF)
            reaper.ImGui_Text(ctx, string.format('  %s / %s   (%.0f%%)   Total: %s',
                fmt_time(current_time),
                fmt_time(region.duration),
                region_progress * 100,
                fmt_time(total_time)))
            reaper.ImGui_PopStyleColor(ctx)
        else
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), 0xCCCCCCFF)
            reaper.ImGui_Text(ctx, ' No region selected')
            reaper.ImGui_PopStyleColor(ctx)
        end
    end
end

function draw_right_column(pl, is_playing)
    local window_height = reaper.ImGui_GetWindowHeight(ctx)
    local child_height = window_height - 80
    if child_height < 50 then child_height = 100 end

    local current_idx_in_pl = 0
    if pl and pl.items then
        for i, item in ipairs(pl.items) do
            if item.regionId == current_region then
                current_idx_in_pl = i
                break
            end
        end
    end

    if reaper.ImGui_BeginChild(ctx, '##region_scroll', 0, child_height, reaper.ImGui_ChildFlags_None(), reaper.ImGui_WindowFlags_None()) then
        if pl and pl.items and #pl.items > 0 then
            local w = reaper.ImGui_GetWindowWidth(ctx) - 8
            local h = 50
            
            -- Авто-прокрутка к текущему треку только когда пользователь не свайпает,
            -- иначе она перебивает ручную прокрутку.
            if is_playing and current_idx_in_pl > 0 and not swipe_scroll_active then
                local scroll_offset = (current_idx_in_pl - 1) * h - (child_height / 3)
                if scroll_offset < 0 then scroll_offset = 0 end
                reaper.ImGui_SetScrollY(ctx, scroll_offset)
            end
            
            for i, item in ipairs(pl.items) do
                reaper.ImGui_PushID(ctx, i)
                
                local region = get_region_by_id(item.regionId)
                local name = region and clean_name(region.name) or "??"
                local duration = region and region.duration or 0
                local is_current = (current_region == item.regionId)
                local is_next = false
                
                if is_playing and current_region ~= 0 then
                    local current_idx_tmp = 0
                    for j, it in ipairs(pl.items) do
                        if it.regionId == current_region then
                            current_idx_tmp = j
                            break
                        end
                    end
                    if current_idx_tmp > 0 and i == current_idx_tmp + 1 then
                        is_next = true
                    end
                end
                
                if not region then item.broken = true end
                local mode_icon = item.autoPlay and "▶" or "■"
                
                local bg_color
                local txt_color = 0xFFFFFFFF
                if is_current then
                    bg_color = 0x00AA00FF
                elseif is_next then
                    bg_color = 0x0055CCFF
                elseif item.broken then
                    bg_color = 0x663322FF
                    txt_color = 0xCCCCCCFF
                else
                    bg_color = 0x444444FF
                end
                
                local play_indicator = ""
                if is_current and is_playing then play_indicator = " ▶"
                elseif is_current then play_indicator = "" end
                local next_indicator = is_next and " →" or ""
                local current_marker = is_current and "◆ " or "   "
                
                local label = string.format("%s%s %s%s%s",
                    current_marker, name, mode_icon, play_indicator, next_indicator)
                
                if touch_safe_button(label, w, h, bg_color, txt_color) then
                    if not item.broken then
                        send_cmd("JUMP_TO", item.regionId)
                    end
                end
                
                reaper.ImGui_PopID(ctx)
            end
        else
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), 0xFFAA00FF)
            reaper.ImGui_Text(ctx, ' Playlist is empty')
            reaper.ImGui_PopStyleColor(ctx)
        end

        -- Единоразовая обработка тач-свайпа для всего списка за кадр (ReaImGui не
        -- превращает тач-свайп в MouseWheel). Копим вертикальный сдвиг, при котором
        -- прокручиваем контейнер; клик по пунктам в это время подавлен.
        local hovered = reaper.ImGui_IsWindowHovered(ctx)
        local mouse_down = reaper.ImGui_IsMouseDown(ctx, 0)
        if hovered and mouse_down then
            local mdx, mdy = reaper.ImGui_GetMouseDelta(ctx)
            if math.abs(mdy) > math.abs(mdx) then
                swipe_accum = swipe_accum + mdy
            end
            if math.abs(swipe_accum) >= SWIPE_SCROLL_THRESHOLD then
                swipe_scroll_active = true
            end
            if swipe_scroll_active then
                reaper.ImGui_SetScrollY(ctx, math.max(0, reaper.ImGui_GetScrollY(ctx) - mdy))
            end
        end
        if not mouse_down then
            swipe_accum = 0
            swipe_scroll_active = false
        end

        reaper.ImGui_EndChild(ctx)
    end
end

-- ==================== GUI – ВКЛАДКИ ====================

function draw_player_tab(pl, play_state, is_playing)
    if two_column_mode then
        if reaper.ImGui_BeginTable(ctx, "##player_table", 2, reaper.ImGui_TableFlags_SizingStretchSame()) then
            reaper.ImGui_TableNextColumn(ctx)
            draw_left_column(pl, play_state, is_playing)
            reaper.ImGui_TableNextColumn(ctx)
            draw_right_column(pl, is_playing)
            reaper.ImGui_EndTable(ctx)
        end
    else
        draw_left_column(pl, play_state, is_playing)
        reaper.ImGui_Separator(ctx)
        draw_right_column(pl, is_playing)
    end
end

-- ==================== РЕДАКТОР ====================

function draw_editor_tab(pl)
    local bw, bh = 48, 48
    
    if touch_safe_button('+', bw, bh) then
        local ret, name = reaper.GetUserInputs("New Playlist", 1, "Name", "")
        if ret and name and name ~= "" then
            local new_id = #playlists + 1
            playlists[new_id] = { id = new_id, name = name, items = {} }
            playlist_names[new_id] = string.format("%d: %s", new_id, name)
            save_playlists()
        end
    end
    reaper.ImGui_SameLine(ctx)
    
    local combo_str = make_combo_string(playlist_names)
    local current_idx = current_playlist - 1
    if current_idx < 0 then current_idx = 0 end
    if current_idx >= #playlist_names then current_idx = #playlist_names - 1 end
    
    reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_FramePadding(), 10, 6)
    local changed, new_idx = reaper.ImGui_Combo(ctx, '##edit_pl_sel', current_idx, combo_str)
    reaper.ImGui_PopStyleVar(ctx)
    if changed then
        current_playlist = new_idx + 1
        send_cmd("SELECT", current_playlist)
    end
    reaper.ImGui_SameLine(ctx)
    
    if touch_safe_button('x', bw, bh) then
        if current_playlist and playlists[current_playlist] then
            if playlists[current_playlist].name == "ALL" then
                log("Cannot delete ALL playlist\n")
            else
                table.remove(playlists, current_playlist)
                for i, pl in ipairs(playlists) do pl.id = i end
                playlist_names = {}
                for i, pl in ipairs(playlists) do
                    playlist_names[i] = string.format("%d: %s", i, pl.name)
                end
                if current_playlist > #playlists then current_playlist = #playlists end
                if #playlists == 0 then
                    playlist_names = {"No playlists"}
                    current_playlist = 0
                end
                save_playlists()
                load_playlists()
            end
        end
    end
    reaper.ImGui_SameLine(ctx)
    
    if touch_safe_button('S', bw, bh) then
        save_playlists()
        log("Project saved\n")
    end
    
    reaper.ImGui_SameLine(ctx)
    if pl then
        local total_time = get_playlist_total_time(pl)
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), 0x88CCFFFF)
        reaper.ImGui_Text(ctx, string.format("Total: %s", fmt_time(total_time)))
        reaper.ImGui_PopStyleColor(ctx)
    end

    reaper.ImGui_Separator(ctx)
    
    local window_height = reaper.ImGui_GetWindowHeight(ctx)
    local top_panel_height = 80
    local search_height = 30
    local extra_padding = 40
    local avail_height = window_height - top_panel_height - search_height - 120 - extra_padding
    
    if avail_height < 60 then avail_height = 60 end
    
    reaper.ImGui_PushItemWidth(ctx, reaper.ImGui_GetWindowWidth(ctx) - 20)
    local changed, new_search = reaper.ImGui_InputText(ctx, "##search", search_text, 0, nil)
    if changed then
        search_text = new_search
    end
    reaper.ImGui_PopItemWidth(ctx)
    reaper.ImGui_Dummy(ctx, 0, 4)
    
    if reaper.ImGui_BeginTable(ctx, "##editor_table", 2, reaper.ImGui_TableFlags_SizingStretchSame()) then
        reaper.ImGui_TableNextColumn(ctx)
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), 0x88CCFFFF)
        reaper.ImGui_Text(ctx, "Project Regions")
        reaper.ImGui_PopStyleColor(ctx)
        
        if not regions_cache_valid then
            rebuild_regions_cache()
        end
        
        if reaper.ImGui_BeginChild(ctx, "##all_regions", 0, avail_height, 0) then
            local sorted = {}
            for _, r in pairs(regions_cache) do table.insert(sorted, r) end
            table.sort(sorted, function(a,b) return a.name < b.name end)
            
            local w = reaper.ImGui_GetWindowWidth(ctx) - 16
            local h = 50
            
            local function is_region_in_playlist(region_id)
                if not pl or not pl.items then return false end
                for _, item in ipairs(pl.items) do
                    if item.regionId == region_id then
                        return true
                    end
                end
                return false
            end
            
            local function matches_ignore_case(text, pattern)
                if pattern == "" then return true end
                return string.find(string.lower(text), string.lower(pattern), 1, true) ~= nil
            end
            
            for _, r in ipairs(sorted) do
                if search_text == "" or matches_ignore_case(r.name, search_text) then
                    reaper.ImGui_PushID(ctx, r.id)
                    
                    local in_playlist = is_region_in_playlist(r.id)
                    local bg = in_playlist and 0x228844FF or 0x444444FF
                    
                    local indicator = in_playlist and "✓ " or "  "
                    local label = string.format("%s%s [%s]", indicator, r.name, fmt_time(r.duration))
                    
                    if touch_safe_button(label, w, h, bg, 0xFFFFFFFF) then
                        if pl then
                            local found = false
                            for _, item in ipairs(pl.items) do
                                if item.regionId == r.id then found = true break end
                            end
                            if not found then
                                table.insert(pl.items, { regionId = r.id, autoPlay = false, broken = false })
                                save_playlists()
                            end
                        end
                    end
                    
                    reaper.ImGui_PopID(ctx)
                end
            end
            reaper.ImGui_EndChild(ctx)
        end
        
        reaper.ImGui_TableNextColumn(ctx)
        
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), 0x88CCFFFF)
        reaper.ImGui_Text(ctx, "Playlist Items")
        reaper.ImGui_PopStyleColor(ctx)
        
        if pl and pl.items and #pl.items > 0 then
            if reaper.ImGui_BeginChild(ctx, "##playlist_edit", 0, avail_height, 0) then
                local w = reaper.ImGui_GetWindowWidth(ctx) - 16
                local h = 50
                
                for idx, item in ipairs(pl.items) do
                    reaper.ImGui_PushID(ctx, idx)
                    
                    local region = get_region_by_id(item.regionId)
                    local name = region and clean_name(region.name) or "??"
                    
                    if touch_safe_button("↑", 35, h) then
                        if idx > 1 then
                            pl.items[idx], pl.items[idx-1] = pl.items[idx-1], pl.items[idx]
                            save_playlists()
                        end
                    end
                    reaper.ImGui_SameLine(ctx)
                    
                    if touch_safe_button("↓", 35, h) then
                        if idx < #pl.items then
                            pl.items[idx], pl.items[idx+1] = pl.items[idx+1], pl.items[idx]
                            save_playlists()
                        end
                    end
                    reaper.ImGui_SameLine(ctx)
                    
                    local mode_icon = item.autoPlay and "▶" or "■"
                    local label = string.format("%s %s", mode_icon, name)
                    
                    if touch_safe_button(label, w - 160, h, 0x444444FF, 0xFFFFFFFF) then
                        item.autoPlay = not item.autoPlay
                        save_playlists()
                    end
                    reaper.ImGui_SameLine(ctx)
                    
                    if touch_safe_button("✕", 35, h) then
                        table.remove(pl.items, idx)
                        save_playlists()
                    end
                    
                    reaper.ImGui_PopID(ctx)
                end
                reaper.ImGui_EndChild(ctx)
            end
        else
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), 0xFFAA00FF)
            reaper.ImGui_Text(ctx, "Playlist is empty")
            reaper.ImGui_PopStyleColor(ctx)
        end
        
        reaper.ImGui_EndTable(ctx)
    end
end

-- ==================== ГЛАВНЫЙ ЦИКЛ ====================

function main_loop()
    if not ctx then
        ctx = reaper.ImGui_CreateContext('Playlist Controller')
        if not ctx then return end
    end

    if not big_font then
        big_font = reaper.ImGui_CreateFont('sans-serif', font_size)
        if big_font then
            reaper.ImGui_Attach(ctx, big_font)
        end
    end
    
    if not button_font then
        button_font = reaper.ImGui_CreateFont('sans-serif', button_font_size)
        if button_font then
            reaper.ImGui_Attach(ctx, button_font)
        end
    end
    
    if big_font then
        reaper.ImGui_PushFont(ctx, big_font, font_size)
    end

    if not clipper then
        clipper = reaper.ImGui_CreateListClipper(ctx)
    end

    if not data_loaded then
        rebuild_regions_cache()
        load_playlists()
        update_all_playlist()
        data_loaded = true
    end

    process_web_commands()
    
    update_current_region()
    check_auto_advance()

    if current_playlist then
        reaper.SetExtState(EXT, "CURRENT_PLAYLIST_ID", tostring(current_playlist), false)
    end
    if current_region then
        reaper.SetExtState(EXT, "CURRENT_REGION_ID", tostring(current_region), false)
    end
    set_playback_status()

    local visible, open
    local status, err = pcall(function()
        visible, open = reaper.ImGui_Begin(ctx, 'Playlist Controller', true, reaper.ImGui_WindowFlags_None())
    end)
    if not status then
        if big_font then reaper.ImGui_PopFont(ctx) end
        reaper.defer(main_loop)
        return
    end

    if visible then
        reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_FramePadding(), 8, 6)
        reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_ItemSpacing(), 6, 6)

        if reaper.ImGui_BeginTabBar(ctx, "##tabs", reaper.ImGui_TabBarFlags_None()) then
            if reaper.ImGui_BeginTabItem(ctx, "Player") then
                local pl = playlists[current_playlist]
                local play_state = reaper.GetPlayState()
                local is_playing = is_playing_state(play_state)
                draw_player_tab(pl, play_state, is_playing)
                reaper.ImGui_EndTabItem(ctx)
            end

            if reaper.ImGui_BeginTabItem(ctx, "Editor") then
                local pl = playlists[current_playlist]
                draw_editor_tab(pl)
                reaper.ImGui_EndTabItem(ctx)
            end

            reaper.ImGui_EndTabBar(ctx)
        end

        reaper.ImGui_PopStyleVar(ctx, 2)
        reaper.ImGui_End(ctx)
    end

    if big_font then
        reaper.ImGui_PopFont(ctx)
    end

    if open then
        reaper.defer(main_loop)
    else
        log("GUI closed, script finished")
        ctx = nil
        clipper = nil
        big_font = nil
        button_font = nil
        data_loaded = false
        regions_cache_valid = false
    end
end

-- ==================== ЗАПУСК ====================
log("Starting Playlist Controller v2.5 (WebRC delegates to send_cmd)")
reaper.defer(main_loop)

