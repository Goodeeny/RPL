--[[
Region Playlist Controller v4.0
Управление активностью через флаг rpl_run
При выключении воспроизведение останавливается
Синхронизация плейлистов через PLAYLISTS_CHANGED
Команда SEEK_TO для перемещения к маркеру
Синхронизация репетиции (rehearsal) с тогглом Pre-roll (41818)
Добавлен кэш регионов, проверка целостности данных, улучшенное управление командами
Исправление: при переключении региона (NEXT/PREV/JUMP_TO) в остановленном состоянии транспорт останавливается, а не ставится на паузу
]]

local EXT = "REGIONPLAYLISTS"
local PROJ = "REGIONPLAYLISTS"
local UPDATE_INTERVAL = 0.5
local INTEGRITY_CHECK_INTERVAL = 10 -- проверка целостности каждые 10 секунд

local playlists = {}
local currentPlaylistId = nil
local currentRegionIndex = nil
local playbackState = "STOPPED"
local lastPlayPos = 0
local processing = false

local last_rpl_run = nil
local last_rehearsal = nil
local integrityCheckTimer = 0

-- Кэш регионов
local regionsCache = {}
local regionsCacheValid = false

-- Кэш для команд
local commandCache = {}

function log(msg)
    --[[
    local t = reaper.time_precise()
    local ms = math.floor((t - math.floor(t)) * 1000)
    local ts = os.date("%H:%M:%S") .. string.format(".%03d", ms)
    reaper.ShowConsoleMsg("[" .. ts .. "] " .. msg .. "\n")
    --]]
end

-- ==================== КЭШ РЕГИОНОВ ====================

function rebuildRegionsCache()
    regionsCache = {}
    local i = 0
    while true do
        local ret, isrgn, pos, endpos, name, idx = reaper.EnumProjectMarkers(i)
        if not ret then break end
        if isrgn then
            regionsCache[idx] = { 
                id = idx, 
                name = name, 
                start = pos, 
                ["end"] = endpos 
            }
        end
        i = i + 1
        if i > 5000 then break end -- защита от бесконечного цикла
    end
    regionsCacheValid = true
    --log("Кэш регионов перестроен. Найдено регионов: " .. i)
end

function getRegionById(id)
    if not regionsCacheValid then
        rebuildRegionsCache()
    end
    return regionsCache[id]
end

-- ==================== УПРАВЛЕНИЕ КОМАНДАМИ (ВАРИАНТ 4) ====================

function validateCommand(cmd, section)
    section = section or 0
    local key = section .. "_" .. cmd
    
    if commandCache[key] == nil then
        local _, name = reaper.kbd_enumerateActions(section, cmd)
        commandCache[key] = (name ~= nil and name ~= "")
        if not commandCache[key] then
            --log("Предупреждение: команда " .. cmd .. " не найдена в секции " .. section)
        end
    end
    return commandCache[key]
end

function setToggleCommandState(cmd, enable, section)
    section = section or 0
    
    if not validateCommand(cmd, section) then
        return false
    end
    
    local targetState = enable and 1 or 0
    local currentState = reaper.GetToggleCommandState(cmd)
    
    -- Уже в нужном состоянии
    if currentState == targetState then
        return true
    end
    
    -- Пытаемся установить через SetToggleCommandState
    local success = reaper.SetToggleCommandState(section, cmd, targetState)
    if success then
        reaper.RefreshToolbar2(section, cmd)
        --log("Команда " .. cmd .. " установлена в " .. (enable and "ON" or "OFF"))
        return true
    else
        -- Fallback на Main_OnCommand
        if section == 0 then
            reaper.Main_OnCommand(cmd, 0)
            --log("Команда " .. cmd .. " переключена через Main_OnCommand (fallback)")
            return true
        end
    end
    
    return false
end

-- ==================== ЗАГРУЗКА ПЛЕЙЛИСТОВ ====================

function loadPlaylists()
    playlists = {}
    local ok, countStr = reaper.GetProjExtState(0, PROJ, "PLAYLIST_COUNT")
    local count = tonumber(countStr) or 0
    
    --log("Загрузка плейлистов: ожидается " .. count)
    
    if count == 0 then 
        --log("Нет сохраненных плейлистов")
        return 
    end

    for i = 1, count do
        local ok, data = reaper.GetProjExtState(0, PROJ, "PLAYLIST_" .. i)
        if data and data ~= "" then
            local pl = parsePlaylist(data)
            pl.id = i
            playlists[i] = pl
        end
    end

    -- Валидация текущего плейлиста
    if currentPlaylistId and not playlists[currentPlaylistId] then
        --log("Текущий плейлист ID " .. currentPlaylistId .. " не найден, сброс")
        currentPlaylistId = nil
        currentRegionIndex = nil
    end
    
    -- Если нет текущего плейлиста, но есть плейлисты, выбираем первый
    if not currentPlaylistId and #playlists > 0 then
        currentPlaylistId = 1
        --log("Установлен первый плейлист: ID 1")
    end

    -- Обновляем текущий индекс
    if currentPlaylistId and playlists[currentPlaylistId] then
        currentRegionIndex = findNextValid(playlists[currentPlaylistId], 1)
    end
    
    --log("Загружено плейлистов: " .. #playlists)
end

function parsePlaylist(str)
    local first = str:find(",")
    if not first then return { name = str, items = {} } end
    
    local name = str:sub(1, first-1)
    local itemsPart = str:sub(first+1)
    local items = {}
    
    if itemsPart and itemsPart ~= "" then
        for token in itemsPart:gmatch("[^,]+") do
            local rid, flag = token:match("([^|]+)|([^|]+)")
            if rid and flag then
                local regionId = tonumber(rid)
                if regionId then
                    table.insert(items, {
                        regionId = regionId,
                        autoAdvance = (flag == "1"),
                        broken = false
                    })
                end
            end
        end
    end
    
    return { name = name, items = items }
end

-- ==================== РАБОТА С РЕГИОНАМИ ====================

function findNextValid(pl, startIdx)
    if not pl or not pl.items then return nil end
    for i = startIdx, #pl.items do
        local item = pl.items[i]
        if getRegionById(item.regionId) then
            item.broken = false
            return i
        else
            item.broken = true
        end
    end
    return nil
end

function findPrevValid(pl, startIdx)
    if not pl or not pl.items then return nil end
    for i = startIdx, 1, -1 do
        local item = pl.items[i]
        if getRegionById(item.regionId) then
            item.broken = false
            return i
        else
            item.broken = true
        end
    end
    return nil
end

-- ==================== ФУНКЦИИ ПЕРЕХОДА (ИСПРАВЛЕНА) ====================

function jumpToIndex(idx, shouldPlay)
    --log("jumpToIndex(" .. idx .. ", shouldPlay=" .. tostring(shouldPlay) .. ")")
    local pl = playlists[currentPlaylistId]
    if not pl then 
        --log("Ошибка: нет текущего плейлиста")
        return false 
    end
    
    if idx < 1 or idx > #pl.items then 
        --log("Ошибка: индекс вне диапазона")
        return false 
    end

    local item = pl.items[idx]
    local region = getRegionById(item.regionId)
    if not region then
        --log("Регион ID " .. item.regionId .. " не найден, помечаем broken")
        item.broken = true
        return false
    end

    local wasPlaying = (playbackState == "PLAYING")
    reaper.SetEditCurPos(region.start, true, true)
    currentRegionIndex = idx

    if shouldPlay == true then
        if not wasPlaying then
            reaper.Main_OnCommand(1007, 0)  -- Play
            playbackState = "PLAYING"
        end
    elseif shouldPlay == false then
        reaper.Main_OnCommand(1016, 0)      -- Stop
        playbackState = "STOPPED"
    else
        if wasPlaying then
            playbackState = "PLAYING"
        else
            -- Если воспроизведение не шло, останавливаем транспорт, а не ставим на паузу
            reaper.Main_OnCommand(1016, 0)  -- Stop
            playbackState = "STOPPED"
        end
    end

    updateStatus()
    return true
end

-- Новые функции для ясности
function jumpToIndexAndPlay(idx)
    return jumpToIndex(idx, true)
end

function jumpToIndexAndStop(idx)
    return jumpToIndex(idx, false)
end

function jumpToIndexAndPreserveState(idx)
    return jumpToIndex(idx, nil)
end

-- ==================== КОМАНДЫ УПРАВЛЕНИЯ ====================

function cmdPlay()
    --log("Получена команда PLAY")
    local pl = playlists[currentPlaylistId]
    if not pl then 
        --log("Ошибка: нет текущего плейлиста")
        return 
    end

    if not currentRegionIndex or currentRegionIndex < 1 or currentRegionIndex > #pl.items then
        currentRegionIndex = findNextValid(pl, 1)
    end
    
    if not currentRegionIndex then
        --log("Нет валидных регионов в плейлисте")
        return
    end

    local item = pl.items[currentRegionIndex]
    local region = getRegionById(item.regionId)
    if region then
        reaper.Main_OnCommand(1007, 0)
        playbackState = "PLAYING"
        updateStatus()
        --log("▶ Воспроизведение запущено: " .. region.name)
    end
end

function cmdPause()
    --log("Получена команда PAUSE")
    reaper.Main_OnCommand(1008, 0)
    playbackState = "PAUSED"
    updateStatus()
end

function cmdStop()
    --log("Получена команда STOP")
    reaper.Main_OnCommand(1016, 0)
    playbackState = "STOPPED"
    updateStatus()
end

function cmdNext()
    --log("Получена команда NEXT")
    local pl = playlists[currentPlaylistId]
    if not pl then return end
    
    if not currentRegionIndex then 
        currentRegionIndex = findNextValid(pl, 1) 
    end
    
    if not currentRegionIndex then return end

    local nextIdx = findNextValid(pl, currentRegionIndex + 1)
    if nextIdx then
        jumpToIndexAndPreserveState(nextIdx)
    end
end

function cmdPrev()
    --log("Получена команда PREV")
    local pl = playlists[currentPlaylistId]
    if not pl then return end
    
    if not currentRegionIndex then 
        currentRegionIndex = findNextValid(pl, 1) 
    end
    
    if not currentRegionIndex then return end

    local prevIdx = findPrevValid(pl, currentRegionIndex - 1)
    if prevIdx then
        jumpToIndexAndPreserveState(prevIdx)
    end
end

function cmdJumpTo(regionId)
    --log("Получена команда JUMP_TO, regionId=" .. regionId)
    local pl = playlists[currentPlaylistId]
    if not pl then return end
    
    for i, item in ipairs(pl.items) do
        if item.regionId == regionId then
            jumpToIndexAndPreserveState(i)
            break
        end
    end
end

function cmdSelectPlaylist(plId)
    plId = tonumber(plId)
    --log("Получена команда SELECT_PLAYLIST, id=" .. tostring(plId))
    
    if plId and playlists[plId] then
        currentPlaylistId = plId
        currentRegionIndex = findNextValid(playlists[plId], 1)
        
        if currentRegionIndex then
            local region = getRegionById(playlists[plId].items[currentRegionIndex].regionId)
            if region then
                reaper.SetEditCurPos(region.start, true, true)
            end
        end
        
        cmdStop()
        --log("Выбран плейлист: " .. playlists[plId].name)
    end
end

-- ==================== ПРОВЕРКА ЦЕЛОСТНОСТИ ====================

function checkDataIntegrity()
    -- Проверяем соответствие количества плейлистов
    local ok, countStr = reaper.GetProjExtState(0, PROJ, "PLAYLIST_COUNT")
    local savedCount = tonumber(countStr) or 0
    
    if savedCount ~= #playlists then
        --log("⚠️ Несоответствие целостности данных: сохранено " .. savedCount .. ", загружено " .. #playlists)
        -- Перезагружаем плейлисты
        loadPlaylists()
        updateStatus()
        return false
    end
    
    -- Проверяем валидность текущего плейлиста
    if currentPlaylistId and not playlists[currentPlaylistId] then
        --log("⚠️ Текущий плейлист недействителен, сбрасываем")
        currentPlaylistId = #playlists > 0 and 1 or nil
        currentRegionIndex = nil
        updateStatus()
        return false
    end
    
    return true
end

-- ==================== ОБНОВЛЕНИЕ СТАТУСА ====================

function updateStatus()
    reaper.SetExtState(EXT, "PLAYBACK_STATUS", playbackState, false)
    
    if currentPlaylistId then
        reaper.SetExtState(EXT, "CURRENT_PLAYLIST_ID", tostring(currentPlaylistId), false)
    end
    
    if currentRegionIndex and playlists[currentPlaylistId] then
        reaper.SetExtState(EXT, "CURRENT_REGION_INDEX", tostring(currentRegionIndex), false)
        local item = playlists[currentPlaylistId].items[currentRegionIndex]
        if item and not item.broken then
            reaper.SetExtState(EXT, "CURRENT_REGION_ID", tostring(item.regionId), false)
        end
    end
end

-- ==================== ПРОВЕРКА КОМАНД ====================

function checkCommands()
    local v

    v = reaper.GetExtState(EXT, "PLAY")
    if v ~= "" then
        cmdPlay()
        reaper.DeleteExtState(EXT, "PLAY", false)
    end

    v = reaper.GetExtState(EXT, "PAUSE")
    if v ~= "" then
        cmdPause()
        reaper.DeleteExtState(EXT, "PAUSE", false)
    end

    v = reaper.GetExtState(EXT, "STOP")
    if v ~= "" then
        cmdStop()
        reaper.DeleteExtState(EXT, "STOP", false)
    end

    v = reaper.GetExtState(EXT, "NEXT")
    if v ~= "" then
        cmdNext()
        reaper.DeleteExtState(EXT, "NEXT", false)
    end

    v = reaper.GetExtState(EXT, "PREV")
    if v ~= "" then
        cmdPrev()
        reaper.DeleteExtState(EXT, "PREV", false)
    end

    v = reaper.GetExtState(EXT, "JUMP_TO")
    if v ~= "" then
        local id = tonumber(v)
        if id then cmdJumpTo(id) end
        reaper.DeleteExtState(EXT, "JUMP_TO", false)
    end

    v = reaper.GetExtState(EXT, "SELECT_PLAYLIST")
    if v ~= "" then
        cmdSelectPlaylist(v)
        reaper.DeleteExtState(EXT, "SELECT_PLAYLIST", false)
    end

    v = reaper.GetExtState(EXT, "SEEK_TO")
    if v ~= "" then
        local pos = tonumber(v)
        if pos then
            reaper.SetEditCurPos(pos, true, true)
        end
        reaper.DeleteExtState(EXT, "SEEK_TO", false)
    end
end

-- ==================== ОСНОВНОЙ ЦИКЛ ====================

function mainLoop()
    if processing then return end
    processing = true

    local ok, err = pcall(function()
        local rpl_run = reaper.GetExtState(EXT, "rpl_run")
        local active = (rpl_run == "1")

        -- Обновляем кэш регионов при необходимости
        if not regionsCacheValid then
            rebuildRegionsCache()
        end

        -- Обработка изменения rpl_run
        if last_rpl_run == nil then
            last_rpl_run = rpl_run
        elseif last_rpl_run == "1" and rpl_run == "0" then
            cmdStop()
        end
        last_rpl_run = rpl_run

        -- Обработка изменений плейлистов
        local changed = reaper.GetExtState(EXT, "PLAYLISTS_CHANGED")
        if changed == "1" then
            reaper.DeleteExtState(EXT, "PLAYLISTS_CHANGED", false)
            loadPlaylists()
            rebuildRegionsCache() -- также обновляем кэш регионов
            updateStatus()
        end

        -- Периодическая проверка целостности
        integrityCheckTimer = integrityCheckTimer + UPDATE_INTERVAL
        if integrityCheckTimer >= INTEGRITY_CHECK_INTERVAL then
            integrityCheckTimer = 0
            checkDataIntegrity()
        end

        -- Синхронизация репетиции с Pre-roll
        local rehearsal = reaper.GetExtState(EXT, "rehearsal")
        if active then
            if last_rehearsal == nil then
                last_rehearsal = rehearsal
            elseif last_rehearsal ~= rehearsal then
                setToggleCommandState(41818, rehearsal == "1")
                last_rehearsal = rehearsal
            end
        else
            last_rehearsal = rehearsal
        end

        -- Основная логика воспроизведения
        if active then
            checkCommands()

            if playbackState == "PLAYING" and currentPlaylistId and playlists[currentPlaylistId] then
                local pl = playlists[currentPlaylistId]
                
                if currentRegionIndex and currentRegionIndex >= 1 and currentRegionIndex <= #pl.items then
                    local item = pl.items[currentRegionIndex]
                    
                    if not item.broken then
                        local region = getRegionById(item.regionId)
                        if region then
                            local playPos = reaper.GetPlayPosition()
                            if playPos >= region["end"] - 0.05 then
                                local nextIdx = findNextValid(pl, currentRegionIndex + 1)
                                if nextIdx then
                                    local nextItem = pl.items[nextIdx]
                                    local nextRegion = getRegionById(nextItem.regionId)
                                    if nextRegion then
                                        reaper.SetEditCurPos(nextRegion.start, true, true)
                                        currentRegionIndex = nextIdx
                                        
                                        if nextItem.autoAdvance then
                                            playbackState = "PLAYING"
                                        else
                                            reaper.Main_OnCommand(1008, 0)
                                            playbackState = "PAUSED"
                                        end
                                        updateStatus()
                                    end
                                else
                                    cmdStop()
                                end
                            end
                        else
                            item.broken = true
                            local nextIdx = findNextValid(pl, currentRegionIndex + 1)
                            if nextIdx then
                                jumpToIndexAndPlay(nextIdx)
                            else
                                cmdStop()
                            end
                        end
                    else
                        local nextIdx = findNextValid(pl, currentRegionIndex + 1)
                        if nextIdx then
                            jumpToIndexAndPlay(nextIdx)
                        else
                            cmdStop()
                        end
                    end
                else
                    currentRegionIndex = findNextValid(pl, 1)
                    if currentRegionIndex then
                        jumpToIndexAndPlay(currentRegionIndex)
                    else
                        cmdStop()
                    end
                end
            end
        end

        updateStatus()
    end)

    if not ok then
        --log("ОШИБКА в главном цикле: " .. tostring(err))
    end

    processing = false
    reaper.defer(mainLoop)
end

-- ==================== ИНИЦИАЛИЗАЦИЯ ====================

function init()
    reaper.ClearConsole()
    --log("═══════════════════════════════════════")
    --log("Region Playlist Controller v4.0 запущен")
    --log("═══════════════════════════════════════")

    -- Инициализируем кэш регионов
    rebuildRegionsCache()

    -- Устанавливаем начальное состояние rpl_run
    local current_rpl = reaper.GetExtState(EXT, "rpl_run")
    if current_rpl == "" then
        reaper.SetExtState(EXT, "rpl_run", "1", false)
    end

    -- Загружаем плейлисты
    loadPlaylists()

    -- Восстанавливаем текущий плейлист
    local curId = reaper.GetExtState(EXT, "CURRENT_PLAYLIST_ID")
    if curId == "" then
        curId = reaper.GetProjExtState(0, PROJ, "CURRENT_PLAYLIST_ID")
    end
    
    if curId and curId ~= "" then
        currentPlaylistId = tonumber(curId)
        if not playlists[currentPlaylistId] then
            currentPlaylistId = nil
        end
    end
    
    if not currentPlaylistId and #playlists > 0 then
        currentPlaylistId = 1
    end

    -- Устанавливаем начальную позицию
    if currentPlaylistId then
        currentRegionIndex = findNextValid(playlists[currentPlaylistId], 1)
        if currentRegionIndex then
            local region = getRegionById(playlists[currentPlaylistId].items[currentRegionIndex].regionId)
            if region then
                reaper.SetEditCurPos(region.start, true, true)
            end
        end
    end

    -- Синхронизация репетиции при старте
    if current_rpl == "1" then
        local rehearsal = reaper.GetExtState(EXT, "rehearsal")
        if rehearsal ~= "" then
            setToggleCommandState(41818, rehearsal == "1")
        end
    end

    updateStatus()
    --log("Инициализация завершена")
end

init()
reaper.defer(mainLoop)
