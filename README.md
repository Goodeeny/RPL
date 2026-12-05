# Region Playlist Controller

Система воспроизведения по регионам REAPER: GUI-плеер на **ReaImGui** (Lua) + веб-пульт **WebRC** (HTML).

Проект состоит из двух частей, общающихся через `ExtState`/`ProjExtState`:

- `RPL2.5.lua` — REAPER-скрипт (ReaImGui). GUI «Player»/«Editor», транспорт, автопереход, хранение плейлистов в проекте.
- `RPL2.5.html` — веб-интерфейс WebRC. Управляет плеером из браузера (подходит для планшета/телефона).

**Версия: 2.5**

---

## Возможности

- Плейлисты из регионов проекта; глобальный плейлист `ALL` (авто-наполнение).
- Режим каждого элемента: `▶` — автопереход с воспроизведением, `■` — переход без воспроизведения.
- Транспорт: Play / Pause / Stop / Prev / Next.
- Единая логика кликов для GUI и веба (`send_cmd` в Lua):
  - клик по активному региону → воспроизведение;
  - повторный клик при воспроизведении → пауза;
  - клик по другому региону → активация (без воспроизведения).
- Автопереход по достижении конца региона (`check_auto_advance`).
- Редактор: добавление/удаление элементов, порядок (`↑`/`↓`), поиск по регионам.
- Сохранение плейлистов в `ProjExtState` (сохраняется вместе с проектом).
- Веб-пульт: выбор плейлиста, список с подсветкой текущего/следующего, прогресс-бар.

---

## Требования

- **REAPER** (v6.79+ рекомендуется).
- **[ReaImGui](https://github.com/cfillion/reaimgui)** — установить через ReaPack.
- Для веб-пульта — **[WebRC](https://github.com/ReaTeam/Extensions/wiki/WebRC)**, настроенный на тот же экземпляр REAPER.
  - `RPL2.5.html` открывается в браузере; обмен идёт через `ExtState` секции `REGIONPLAYLISTS`.

> ⚠️ Репозиторий ReaImGui архивирован; проект использует стабильный API и продолжает работать.

---

## Установка

1. Установите ReaImGui через ReaPack.
2. Скопируйте `RPL2.5.lua` в папку скриптов REAPER (`Options → Show REAPER resource path → Scripts`).
3. В REAPER: `Actions → Show action list → New action → Load ReaScript…` → выберите `RPL2.5.lua` → запустите.
4. Откройте `RPL2.5.html` в браузере (для веб-пульта) и убедитесь, что WebRC запущен.

---

## Обмен данными (WebRC ↔ Lua)

```mermaid
sequenceDiagram
    participant W as WebRC (webrc.html)
    participant R as REAPER (PlaylistController.lua)
    W->>R: SET/EXTSTATE REGIONPLAYLISTS/* (PLAY, STOP, JUMP_TO, SELECT_PLAYLIST…)
    R->>R: process_web_commands() каждый кадр
    R->>R: send_cmd(...) — единая логика
    R->>W: SetExtState CURRENT_REGION_ID / PLAYBACK_STATUS / PLAYLISTS_CHANGED
    W->>W: requestPlaybackStatus (каждые 300 мс)
    W->>R: GET/EXTSTATE/… + TRANSPORT
```

**Команды из веба:** `PLAY`, `STOP`, `PAUSE`, `NEXT`, `PREV`, `JUMP_TO`, `SELECT_PLAYLIST`, `SEEK_TO`, `REFRESH_REGIONS`.

---

## Известные ограничения

| Область | Ограничение |
|---|---|
| Сенсорный экран (Linux) | В X11/Wayland касания плохо транслируются в ImGui: тап может требовать двух касаний, свайп не прокручивает список. Это ограничение бэкенда REAPER/ImGui, а не скрипта. |
| `TRANSPORT`-ответ | Веб шлёт `wwr_req("TRANSPORT")`; ответ должен отдавать WebRC-экшен. |
| Лимиты | Lua: до 200 регионов в кэше; HTML: до 500 регионов, до 50 плейлистов. |

См. подробный разбор в [`ANALYSIS.md`](ANALYSIS.md).

---

## Структура репозитория

```
.
├── RPL2.5.lua      # REAPER-скрипт (ReaImGui), v2.5
├── RPL2.5.html     # веб-пульт WebRC, v2.5
├── ANALYSIS.md     # архитектура и чек-лист исправлений
├── CHANGELOG.md    # история версий
├── README.md
└── LICENSE
```

---

## Лицензия

MIT — см. [`LICENSE`](LICENSE).
