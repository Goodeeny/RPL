# Changelog

Формат основан на [Keep a Changelog](https://keepachangelog.com/ru/1.1.0/).

## [2.5] — 2026-12-06

### Добавлено
- Публикационная структура: `README.md`, `LICENSE`, `CHANGELOG.md`, `.gitignore`.
- Файлы публикации: `RPL2.5.lua`, `RPL2.5.html`.

### Изменено
- `send_cmd` разбит на `cmd_jump_to` / `cmd_select` / `cmd_refresh`; `send_cmd` — тонкий диспетчер.
- Ветка `REFRESH` переиспользует `load_playlists` / `update_all_playlist` / `save_playlists`.
- Хелперы транспорта: `is_playing_state()`, `set_playback_status()`.
- `main_loop`: кэш регионов строится до `load_playlists()`.

### Исправлено
- Удалены дублирующие ветки `JUMP_TO` и `SELECT` внутри `send_cmd`.
- `touch_safe_button` возвращает результат `ImGui_Button` по отпусканию (вместо `IsItemActivated`).
- Прокрутка списка жестом обрабатывается один раз за кадр (не в каждой кнопке).

### Известные проблемы
- Сенсорный экран на Linux: двойной тап / отсутствие свайпа — ограничение REAPER/ImGui-бэкенда.

## [2.8] — ранее

- Единый источник логики кликов в `send_cmd`.
- NEXT/PREV пропускают битые регионы; зацикливание по краям.
- Автопереход упрощён; автосохранение проекта убрано из `save_playlists`.
