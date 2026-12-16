[English](README.md) | **Русский**

# SMP Lua SDK

Сервер SMP — это ядро SMP и игровой режим на Lua 5.4. Здесь лежит SDK каждой линии SMP, чтобы вы читали именно то API, на котором работает ваш сервер, и сборки сервера каждой линии для Windows и Linux.

## Версии

Сервер сообщает версию в виде `major.minor.patch`. У патчей одной линии одинаковое Lua API, поэтому SDK хранится по линиям. Игрокам нужен клиент SMP той же линии, что и сервер.

| Линия SDK | Сервер | Выпуск | Lua API | Скачать сервер |
|---|---|---|---|---|
| [0.10](versions/0.10) | 0.10.0, C++ поверх GameNetworkingSockets | 17.12.2026 | 227 функций, 45 событий | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.10.0) |
| [0.9](versions/0.9) | 0.9.0, Go | 04.12.2026 | 173 функции, 29 событий | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.9.0) |
| [0.8](versions/0.8) | 0.8.1, Go | 04.12.2026 | 173 функции, 29 событий | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.8.1) |
| [0.7](versions/0.7) | 0.7.0, Go | 04.12.2026 | 173 функции, 29 событий | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.7.0) |
| [0.6](versions/0.6) | 0.6.1, Go | 03.12.2026 | 161 функция, 27 событий | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.6.1) |

Нынешние лаунчеры SMP подключаются только через GameNetworkingSockets, то есть к серверам 0.10. Go-серверы линий 0.6–0.9 лежат здесь для режимов, написанных под эти линии; им нужен внешний интерпретатор Lua 5.4 (`-lua`).

В [CHANGES.md](CHANGES.md) перечислено, какие функции, параметры и события добавила или убрала каждая линия (на английском).

## Что лежит в линии

| Путь | Что внутри |
|---|---|
| `API.md` | Все функции и события линии и линия, в которой каждое появилось |
| `docs/LUA-API.md` | Руководство: события, команды, диалоги, сущности, хранилище, с примерами |
| `api.json` | Имена функций и параметры, взятые из настоящего Lua-хоста |
| `runtime/lua_host.lua` | Точная копия Lua-хоста этого сервера без правил RP |
| `examples/` | Стартовый режим и другие небольшие примеры |
| `check/` (0.10) или `check.py` (0.6–0.9) | Локальная проверка режима |
| `catalogs/`, `docs/TITLE-CATALOG.md` | Справочники машин, оружия, значков карты и имён для сборки игры |
| `manifest.json` | Коммит SMP-Server и SHA-256 каждого файла |

Документация внутри линий на английском.

## Как написать режим

Режим — это папка с `main.lua`. Он регистрирует обработчики и команды через `smp`:

```lua
local names = {}
smp.on("join", function(id, name) names[id] = name end)
smp.on("spawn", function(id) return {-2352.71, -5522.37, 7.018, 0, 1} end)
smp.command("hello", function(id) return "Привет, " .. names[id] end)
```

С 0.10 режим может отвечать каждому игроку на его языке: `smp.getPlayerLanguage(id)` возвращает `"ru"` или `"en"` для клиентов 0.10 и `nil` для более старых.

Перед запуском сервера проверьте режим SDK 0.10 (нужны Rust 1.92+ и Lua 5.4):

```console
cargo run --locked --manifest-path versions/0.10/check/Cargo.toml -- path/to/main.lua --lua lua
```

Проверка прогоняет настоящий хост через запуск, вход и появление игрока на данных в памяти. Сеть, хранилище и саму игру она не проверяет.

## Как запустить сервер

Скачайте из таблицы архив своей линии и системы, распакуйте и запустите сервер из своей папки:

```console
smp-server -gamemode path/to/main.lua -state data/world.json -listen 127.0.0.1:7777
```

В каждом архиве есть README с точной командой и уведомления о сторонних лицензиях; контрольные суммы лежат в `SHA256SUMS` в выпуске. Серверу 0.10, доступному из интернета, нужен сертификат GNS на его публичный адрес, подписанный командой SMP, и флаг `-public-join`. Как его получить и попасть в список Hosted в лаунчере — на [6mp.pro](https://6mp.pro/ru/creators.html).

## Сопровождающим

Новая линия кладётся в `versions/<major.minor>/` экспортом из SMP-Server: `cargo run --locked --manifest-path tools/Cargo.toml --bin smp-sdk-export -- <папка>`. Затем `python tools/sdk_index.py` пересобирает `API.md` и `CHANGES.md`, а архивы сервера выкладываются выпуском `server-<версия>`. Линии 0.6–0.9 выгружены из истории SMP-Server под именами файлов их собственного экспортёра (`sdk/export.py`).

SDK распространяется по лицензии MIT ([versions/0.10/LICENSE](versions/0.10/LICENSE)).
