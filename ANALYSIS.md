# RPL — анализ и чек-лист исправлений

Система из двух частей:
- `RPL2.5.lua` — REAPER‑скрипт (ReaImGui): GUI «Плеер»/«Редактор», транспорт, автопереход, хранение плейлистов.
- `RPL2.5.html` — веб‑пульт (встроенный веб-интерфейс REAPER, через `main.js`), общается с Lua через `ExtState`.

## Архитектура обмена

```mermaid
sequenceDiagram
    participant W as Web (HTML)
    participant R as REAPER (Lua)
    W->>R: SET/EXTSTATE/... (PLAY, STOP, JUMP_TO, SELECT_PLAYLIST...)
    R->>R: process_web_commands() раз в кадр
    R->>R: send_cmd(...) — единый источник истины
    R->>W: SetExtState CURRENT_REGION_ID / PLAYBACK_STATUS / PLAYLISTS_CHANGED
    W->>W: requestPlaybackStatus (каждые 300мс)
    W->>R: GET/EXTSTATE/... + TRANSPORT
    R->>W: wwr_onreply()
```

---

## Чек-лист

| # | Приоритет | Статус | Пункт | Что сделано |
|---|-----------|--------|-------|-------------|
| J | 🔴 | ✅ | Веб не узнавал об изменениях из редактора GUI | В `requestPlaybackStatus` добавлен опрос `PLAYLISTS_CHANGED` и `FORCE_REFRESH` |
| A | 🔴 | ✅ | Дубль логики PLAY в Lua и JS | `sendCommand('PLAY')` в HTML шлёт только `PLAY/1`; вся логика в `send_cmd("PLAY")` |
| B | 🔴 | ✅ | Клик по элементу реализован в JS отдельно | `onPlaylistItemClick` шлёт только `JUMP_TO`; логика в `send_cmd("JUMP_TO")` |
| C | 🔴 | ✅ | `SELECT_PLAYLIST` сбрасывал регион по‑разному + лишний STOP | HTML шлёт только `SELECT_PLAYLIST`; `send_cmd("SELECT")` сам стопит и активирует первый регион |
| D | 🟠 | ✅ | NEXT/PREV не пропускали битые | Общий `get_valid_indices()`; NEXT/PREV идут по валидным, как автопереход |
| E | 🟠 | ✅ | NEXT/PREV пусто при `current_region == 0` | При отсутствии текущего NEXT → первый, PREV → последний; зацикливание по краям |
| F | 🟠 | ✅ | Магическая задержка 80 мс при PLAY после JUMP_TO | Убрана: PLAY полностью в Lua |
| G | 🟠 | ✅ | `autoPlay` (Lua) vs `autoAdvance` (JS) | В HTML везде `autoPlay` |
| H | 🟠 | ✅ | `ensureAllPlaylist` ставил `autoAdvance:true`, Lua — `autoPlay:false` | Оба ставят `autoPlay = false` в автодобавлении в ALL |
| I | 🟡 | ✅ | Избыточное условие в `check_auto_advance` | Упрощено до `current_pos >= region.end_pos - 0.1` |
| M | 🟡 | ✅ | Версии расходились (v2.7 / v2.2 / файл 2.1) | Комментарии приведены к v2.5 |
| N | 🟡 | ✅ | `log()` был закомментирован | Логирование под флагом `LOG_ENABLED = false` |
| O | 🟡 | ✅ | `save_playlists` сохранял проект на каждый клик (`Main_OnCommand 40026`) | Авто‑Save проекта убран; плейлисты остаются в `ProjExtState` и сохранятся с проектом |
| — | 🟠 | ✅ | Дублирующий обработчик `SELECT_PLAYLIST` из `ProjExtState` | Удалён, оставлен только ExtState‑путь |
| S | 🟠 | ✅ | Дублирующие ветки `JUMP_TO` и `SELECT` внутри `send_cmd` | Удалены (мёртвый код, недостижим из‑за ранних `elseif`) |
| T | 🟡 | ✅ | Повтор `(play_state & 1 == 1) or (play_state & 4 == 4)` в 4 местах | Вынесено в хелпер `is_playing_state()` |
| U | 🟡 | ✅ | `SetExtState(..., "PLAYBACK_STATUS")` разбросан по 6 местам | Централизовано в `set_playback_status()` |
| V | 🟠 | ✅ | `send_cmd` — монолитная ветвистая функция | Разбит на `cmd_jump_to` / `cmd_select` / `cmd_refresh`; `send_cmd` — тонкий диспетчер |
| W | 🟠 | ✅ | `REFRESH` вручную дублировал `load_playlists`/`update_all_playlist`/`save_playlists` | Переиспользованы `load_playlists`/`update_all_playlist`/`save_playlists`; восстановление региона — через `playlist_index_of`/`get_valid_indices` |

### Осталось / на будущее

| # | Приоритет | Пункт | Рекомендация |
|---|-----------|-------|--------------|
| K | 🟠 | Лимиты регионов: Lua 200, HTML 500 | Вынести в один предел (например, `EnumProjectMarkers` без жёсткого лимита) |
| L | 🟡 | `PLAYLIST_COUNT` ограничен 50 в HTML, в Lua — нет | Согласовать лимит |
| P | 🟡 | `get_region_by_id` может перестроить кэш во время итерации | Зафиксировать инвалидацию перед циклами |
| Q | 🟡 | Поиск в редакторе фильтрует только левую колонку | При желании связывать с правой колонкой |
| — | 🟡 | Нет drag&drop в редакторе | Только кнопки ↑/↓/✕ |
| — | 🟠 | `TRANSPORT`‑ответ: HTML шлёт `wwr_req("TRANSPORT")`, но в Lua не найдено отправителя `TRANSPORT\t…` | Его отдаёт штатный `main.js` (веб-мост REAPER); проверить, что `main.js` лежит в `reaper_www_root` |

---

## Проверка

- `RPL2.4.lua` — синтаксис валиден (парсер `luaparser`).
- Inline‑JS из `RPL2.1.html` — синтаксис валиден (парсер `esprima`).
- Diagnostics Lua: 0 errors (только `Undefined global reaper` — это норма для REAPER API без стабов).
- v2.5: структура `send_cmd`/`cmd_*` проверена вручную (баланс `if/elseif/end`), версии в обоих файлах — v2.5.

> LIVE‑проверку в REAPER в этой среде выполнить нельзя — нужен запуск скрипта в самом REAPER и открытие веб-пульта.
