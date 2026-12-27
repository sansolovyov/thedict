# AGENTS.md

House rules and quick reference for working in **thedict**.

## Repo Layout

- `core/` — Zig (`0.17.1`) core engine + vendored SQLite3 (`vendor/sqlite/sqlite3.c`, FTS5 enabled).
  - `core/src/` — Zig modules (`root.zig`, `c_api.zig`, `sqlite.zig`, `dict_db.zig`, `library.zig`, `render.zig`, `importers/`, `main.zig`).
  - `core/include/` — Public C11 ABI header (`thedict.h`) and Clang module map (`module.modulemap`).
  - `core/build.zig`, `core/build.zig.zon` — Build graph producing `libthedict.a` (or `.so`/`.dylib`), headers, and `thedict` CLI.
- `apple/` — Swift Package (`TheDictCore`, `TheDictUI`) and `apple/scripts/build-xcframework.sh` for iOS/macOS XCFramework packaging.
- `.github/` — CI workflows (Linux core tests, Apple/iOS builds).
- `mise.toml` — Pinned toolchain versions.

## Toolchain

Zig is pinned in `mise.toml` (`0.17.1`). Always invoke Zig via `mise` if `zig` is not directly on `PATH`:

```bash
mise install
mise exec -- zig version
```

## Build & Test Commands

Run from `core/`:

```bash
# Fast Debug dev build (libthedict.a + headers + CLI)
mise exec -- zig build

# Run all Zig unit tests (core + C ABI)
mise exec -- zig build test

# ReleaseFast build (used for benchmarks & full installs)
mise exec -- zig build -Doptimize=ReleaseFast

# Library + C headers only (no CLI; used for iOS/macOS cross-builds)
mise exec -- zig build lib -Doptimize=ReleaseFast

# Optional: dynamic library (.so / .dylib) instead of static archive
mise exec -- zig build -Dlinkage=dynamic
```

### SQLite Build Note

`core/build.zig` compiles `vendor/sqlite/sqlite3.c` once per target as a standalone `ReleaseFast` object (`b.addObject`) and links that object into `core_mod` (and therefore into `libthedict.a`, `thedict`, and tests).
- Incremental Zig edits do **not** recompile SQLite.
- Switching Zig optimize modes (`Debug` <-> `ReleaseFast`) reuses the cached SQLite object.
- `core/zig-out/lib/libthedict.a` is **self-contained** and bundles all `sqlite3_*` symbols so external C/Swift/XCFramework callers only link `libthedict.a`.

## C ABI Verification

After building `core/zig-out/`, verify that `libthedict.a` exports both `thedict_*` and `sqlite3_*` symbols and links cleanly as strict C11:

```bash
# 1. Verify self-contained archive symbols (both thedict_* and sqlite3_* required)
syms="$(nm -g core/zig-out/lib/libthedict.a)"
for sym in thedict_open thedict_import_stardict sqlite3_open_v2; do
    echo "$syms" | grep -E " T _?${sym}$"
done

# 2. Strict C11 compile, link, and run smoke test (Linux: -lpthread -ldl -lm)
cat <<'EOF' > /tmp/thedict_c11_smoke.c
#include "thedict.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    char *err = NULL;
    TheDictLibrary *lib = thedict_open("/tmp/thedict-c11-smoke", &err);
    assert(lib != NULL && err == NULL);
    char *dicts = thedict_list_dictionaries(lib, &err);
    assert(dicts != NULL && err == NULL);
    thedict_free_string(dicts);
    thedict_close(lib);
    return 0;
}
EOF
clang -std=c11 -Wall -Wextra -Werror \
    -Icore/zig-out/include /tmp/thedict_c11_smoke.c \
    core/zig-out/lib/libthedict.a -lpthread -ldl -lm \
    -o /tmp/thedict_c11_smoke && /tmp/thedict_c11_smoke
rm -rf /tmp/thedict_c11_smoke /tmp/thedict_c11_smoke.c /tmp/thedict-c11-smoke
```

## Git & Worktree Rules

- Respect lane ownership boundaries; do not edit files outside your assigned scope.
- Never commit build artifacts or local data (`.zig-cache/`, `zig-out/`, `.build/`, `*.thedict`, `*.db`, `data/`).
- Before finishing a branch, rebase onto `main`, re-run all build/test/ABI checks after the final edit, and commit cleanly on your branch. Do not merge to `main` or push unless explicitly instructed.
