# the dïct

Крос-платформенний офлайн-словник із підтримкою багатьох словників (`thedict` — заміна macOS `Dictionary.app` для iOS / Android / macOS).

## Архітектура

- **`core/` — рушій на Zig (`0.17.1`) + вбудований SQLite3 (`3.55.0` з `FTS5`):**
  - Один SQLite-файл на словник (`dicts/<id>.thedict`) + легка бібліотека налаштувань/історії/закладок (`library.db`).
  - **Імпортери:**
    - **MDict (`.mdx` + `.mdd` + `.css`)** — v1.2/v2.0, `zlib` / `LZO1X` / raw, `Encrypted="2"` (RIPEMD-128), `@@@LINK=` редиректи інфлексій/синонімів, автопідхоплення `.mdd`/`.css`.
    - **Slob (`.slob`, Aard 2)** — `zlib` / `lzma2` / raw, спільні блоби-синоніми, CSS/медіа-ресурси.
    - **Нативний `.thedict` (SQLite)** — пряме підключення (`attach`) без повторного імпорту.
  - **Гібридний HTML/CSS-рендер (`src/render.zig`):**
    - Віддає самодостатній HTML5 для `WKWebView` / Android `WebView`.
    - Три режими стилів на кожен словник: `Dictionary + App Theme` (ізольований CSS словника + токени теми `light`/`dark`/`sepia` + масштаб шрифту), `Unified Typography` (примусова єдина типографіка), `Original Dictionary CSS`.
    - Попередньо витягнуті 1-рядкові `snippet`-и для миттєвого пошуку з превʼю у списку результатів.
  - **Чистий C ABI (`core/include/thedict.h` + `module.modulemap`):** готовий для Swift (iOS/macOS), **Skip Fuse** (Android), або нативного JNI.
- **`apple/` — Swift Package (`TheDictCore` + `TheDictUI`):**
  - `TheDictCore`: потокобезпечний `actor TheDictLibrary` поверх `CTheDict`.
  - `TheDictUI`: SwiftUI-інтерфейс із миттєвим пошуком + превʼю-сніпетами, горизонтальною стрічкою фільтрації словників (`All` | `<Dict>`), навігацією по клікабельних `entry://` посиланнях, історією, закладками та менеджером словників.

## Швидкий старт

### 1. Встановлення інструментів (`mise`)

```bash
mise install
```

### 2. Збірка та тести рушія (Zig)

```bash
cd core
zig build test
zig build -Doptimize=ReleaseFast
```

Артефакти зʼявляться в `core/zig-out/`:
- `lib/libthedict.a` — статична бібліотека (або `-Dlinkage=dynamic` для `.so`/`.dylib`)
- `include/thedict.h`, `include/module.modulemap`
- `bin/thedict` — CLI для імпорту, пошуку й рендеру HTML

### 3. CLI-приклади

```bash
# Імпорт Webster's 1913 у форматі MDict (автоматично підхопить .mdd та .css поруч)
./core/zig-out/bin/thedict --data ./data import-mdict /path/to/webster1913.mdx

# Імпорт Slob
./core/zig-out/bin/thedict --data ./data import-slob /path/to/dict.slob

# Швидкий префіксний пошук зі сніпетами
./core/zig-out/bin/thedict --data ./data search "serendip"

# Перегляд і збереження відрендереного HTML
./core/zig-out/bin/thedict --data ./data lookup "serendipity" --theme sepia --html-out /tmp/serendipity.html
```

### 4. Збірка XCFramework для iOS / macOS (на Mac із Xcode)

```bash
./apple/scripts/build-xcframework.sh
```

Після цього пакет `apple/Package.swift` можна підключити в Xcode-проєкт (iOS / macOS) або використовувати як основу для Skip Fuse.

## Схема `.thedict` (SQLite v1)

- `meta(key TEXT PRIMARY KEY, value TEXT)` — метадані словника (`schema_version`, `id`, `title`, `short_title`, `description`, `source_format`, `entry_count`, `headword_count`, `has_css`).
- `articles(id INTEGER PRIMARY KEY, body BLOB, compression INTEGER, snippet TEXT)` — стиснутий (`zlib`) HTML + попередньо витягнутий 1-рядковий `snippet`.
- `headwords(id INTEGER PRIMARY KEY, norm_key TEXT, display_key TEXT, article_id INTEGER, kind INTEGER)` з індексом `(norm_key, kind, id)` — миттєвий префіксний пошук та інфлексії/редиректи.
- `resources(path TEXT PRIMARY KEY, mime TEXT, data BLOB)` — CSS, шрифти, зображення, аудіо.
