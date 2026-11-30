# REFramework: заметки к документации

Документация: <https://refdocs.praydog.com/>. Локальная копия исходников — `docs/reframework-book/` (в `.gitignore`; получить: `git clone --depth 1 https://github.com/praydog/REFramework-book docs/reframework-book`, обновить: `git -C docs/reframework-book pull`).

Версия, на которой всё проверялось: REFramework v1.5.9.1+521, игра обновлена 04.11.2026.

## Где что искать в копии

| Нужно | Файл в `docs/reframework-book/src/` |
|---|---|
| `sdk.*` (хуки, типы, синглтоны, создание объектов) | `api/sdk.md` |
| Файлы: `fs.*`, `io.*`, префиксы путей | `api/fs.md` |
| Что отключено в стандартных библиотеках Lua | `api/general/Lua-Standard-Libraries.md` |
| Аргументы и возвращаемые значения методов игры | `api/general/Notes-on-Method-Arguments.md`, `Notes-on-Return-Types.md` |
| `re.*` (обработчики кадра, UI) | `api/re.md` |
| `imgui.*` | `api/imgui.md` |
| Управляемые объекты, поля, чтение/запись по смещению | `api/types/REManagedObject.md`, `RETypeDefinition.md`, `REMethodDefinition.md`, `REField.md` |
| Ресурсы, массивы | `api/types/REResource.md`, `SystemArray.md` |
| Примеры | `examples/Example-Snippets.md`, `Example-Scripts.md` |
| Всё одним файлом (для поиска) | `amalgamated_file.md` в корне копии |

## Что подтверждено документацией

- Пути в `io.open`, `fs.*`, `json.*` — только относительные, по умолчанию от `reframework/data/`; `..` запрещён; запись `.dll` и `.exe` запрещена.
- Префиксы: `$natives/` — папка `natives` игры, `$autorun/` — `reframework/autorun/`.
- `os.remove`, `os.rename`, `os.execute`, `os.exit`, `os.getenv`, `os.setlocale` отключены; `io.popen` отключён. Скрипт может создать или перезаписать файл, но не удалить и не переименовать.
- Буфер обмена: `imgui.set_clipboard(text)`, `sdk.copy_to_clipboard(text)`.
- Есть `fs.glob(filter, modifier)` — список файлов по регулярному выражению (в моде пока не используется).

## Чего в документации нет (установлено в игре)

- `sdk.get_tdb` в Lua нет: перебрать все типы игры нельзя, только `sdk.find_type_definition(имя)`.
- `obj:read_qword(offset)` и остальные `read_*` за пределами самого объекта возвращают нули. Произвольную память читаем и пишем через `System.Buffer.Memmove(byte&, byte&, UIntPtr)` и управляемый массив байтов — см. `fish_cooking/memory.lua`.
- `sdk.create_resource` для `via.movie.MovieResource` даёт пустой ресурс (кодек 0); подстановка его в компонент ролика вешает игру.
- `sdk.create_userdata("app.MovieResource", путь)` читает файл с диска (нужен `Loose File Loader`), но поля заполняются только к следующему кадру.
- У `via.Prefab` в этой версии игры нет `set_Path`.
- Хук на метод может не срабатывать, если игра вызывает его из скомпилированного кода напрямую (`ui041901.getCampBuffDefine`, `CampController.requestMeal*`, `MovieManager.playMovie`). Отсутствие вызовов хука не значит, что метод не выполняется.
- Вызов `app.ItemManager.getItem(System.Int32, System.Int32, app.Character)` из `re.on_draw_ui` с персонажем из `app.CharacterManager.get_ManualPlayer()` дал нарушение доступа внутри метода и зависание игры (15.11.2026). Причина не выяснена (поток отрисовки или аргументы); выдачу предметов из скрипта не использовать без отдельной разведки.
- `Reset Scripts` не возвращает состояние игры: правки в памяти и в объектах остаются. Сбрасывать скрипты при закрытом меню готовки.
