#ifndef THEDICT_H
#define THEDICT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TheDictLibrary TheDictLibrary;

typedef enum TheDictTheme {
    THEDICT_THEME_LIGHT = 0,
    THEDICT_THEME_DARK  = 1,
    THEDICT_THEME_SEPIA = 2,
} TheDictTheme;

typedef enum TheDictCssMode {
    THEDICT_CSS_DICT_WITH_THEME = 0, // Use dictionary CSS + inject app theme tokens/overrides
    THEDICT_CSS_UNIFIED         = 1, // Ignore dictionary CSS; render with clean unified app typography
    THEDICT_CSS_DICT_RAW        = 2, // Use dictionary CSS as-is with minimal container reset
} TheDictCssMode;

typedef enum TheDictHistorySort {
    THEDICT_HISTORY_SORT_RECENT         = 0, // Most recently looked up first
    THEDICT_HISTORY_SORT_MOST_LOOKED_UP = 1, // Highest lookup_count first, tie-break by recency
} TheDictHistorySort;

// --- Lifecycle ---

/// Open (or initialize) a dictionary library in `data_dir`.
/// Returns NULL on error and populates `*err_out` (caller frees via `thedict_free_string`).
TheDictLibrary* thedict_open(const char* data_dir, char** err_out);

/// Close the library and release all SQLite handles and memory.
void thedict_close(TheDictLibrary* lib);

/// Free a NUL-terminated UTF-8 string returned by any `thedict_*` function.
void thedict_free_string(char* str);

/// Free a binary buffer returned by `thedict_get_resource`.
void thedict_free_bytes(uint8_t* data, size_t len);

// --- Dictionary import & management ---

/// Import an MDict dictionary (.mdx, plus optional .mdd and optional .css).
/// If `mdd_path` or `css_path` is NULL, sibling files next to `mdx_path` are auto-detected.
/// Returns a JSON object describing the imported dictionary, or NULL on error.
char* thedict_import_mdict(
    TheDictLibrary* lib,
    const char* mdx_path,
    const char* mdd_path,
    const char* css_path,
    char** err_out
);

/// Import a Slob (.slob) dictionary file.
/// Returns a JSON object describing the imported dictionary, or NULL on error.
char* thedict_import_slob(
    TheDictLibrary* lib,
    const char* slob_path,
    char** err_out
);

/// Import a StarDict dictionary (.ifo, plus sibling .idx, .dict/.dict.dz, optional .syn and res/).
/// Returns a JSON object describing the imported dictionary, or NULL on error.
char* thedict_import_stardict(
    TheDictLibrary* lib,
    const char* ifo_path,
    char** err_out
);

/// Import an ABBYY Lingvo DSL dictionary (.dsl or .dsl.dz, plus optional .ann, _abrv.dsl, icon, and media).
/// Returns a JSON object describing the imported dictionary, or NULL on error.
char* thedict_import_dsl(
    TheDictLibrary* lib,
    const char* dsl_path,
    char** err_out
);

/// Attach an existing `.thedict` SQLite dictionary file to the library.
/// Returns a JSON object describing the dictionary, or NULL on error.
char* thedict_attach_dict(
    TheDictLibrary* lib,
    const char* thedict_path,
    char** err_out
);

/// Return a JSON array of all registered dictionaries ordered by `sort_order`.
char* thedict_list_dictionaries(TheDictLibrary* lib, char** err_out);

/// Enable (`enabled != 0`) or disable (`enabled == 0`) a dictionary. Returns 0 on success.
int32_t thedict_set_dictionary_enabled(
    TheDictLibrary* lib,
    const char* dict_id,
    int32_t enabled,
    char** err_out
);

/// Set the rendering CSS mode (`TheDictCssMode`) for a dictionary. Returns 0 on success.
int32_t thedict_set_dictionary_css_mode(
    TheDictLibrary* lib,
    const char* dict_id,
    int32_t css_mode,
    char** err_out
);

/// Reorder dictionaries according to `dict_ids[0..count]`. Returns 0 on success.
int32_t thedict_set_dictionary_order(
    TheDictLibrary* lib,
    const char* const* dict_ids,
    size_t count,
    char** err_out
);

/// Remove a dictionary from the library. If `delete_file != 0`, removes its `.thedict` file on disk.
/// Returns 0 on success.
int32_t thedict_remove_dictionary(
    TheDictLibrary* lib,
    const char* dict_id,
    int32_t delete_file,
    char** err_out
);

// --- Morphology / Lemma Packs ---

/// Import a UTF-8 TSV file (`form\tlemma[\trank]`) into `data_dir/lemmas/<id>.lemma` and register it.
/// Returns a JSON object describing the imported lemma pack, or NULL on error.
char* thedict_import_lemmas_tsv(
    TheDictLibrary* lib,
    const char* tsv_path,
    const char* lang,
    const char* title,
    char** err_out
);

/// Attach an existing `.lemma` SQLite morphology pack in-place.
/// Returns a JSON object describing the lemma pack, or NULL on error.
char* thedict_attach_lemma_pack(
    TheDictLibrary* lib,
    const char* lemma_db_path,
    char** err_out
);

/// Return a JSON array of all registered lemma packs ordered by `sort_order`.
char* thedict_list_lemma_packs(TheDictLibrary* lib, char** err_out);

/// Enable (`enabled != 0`) or disable (`enabled == 0`) a lemma pack. Returns 0 on success.
int32_t thedict_set_lemma_pack_enabled(
    TheDictLibrary* lib,
    const char* pack_id,
    int32_t enabled,
    char** err_out
);

/// Remove a lemma pack from the library. If `delete_file != 0`, removes its `.lemma` file on disk.
/// Returns 0 on success.
int32_t thedict_remove_lemma_pack(
    TheDictLibrary* lib,
    const char* pack_id,
    int32_t delete_file,
    char** err_out
);

// --- Dictionary groups ---

/// Return a JSON array of all dictionary groups ordered by `sort_order`:
/// `[{"id":"english","name":"English","icon":"globe","sort_order":0,"dict_ids":["oxford","webster"]}]`
char* thedict_list_groups(TheDictLibrary* lib, char** err_out);

/// Create or update a dictionary group.
/// If `group_id` is NULL or empty, a new group is created with an auto-generated slug ID.
/// Otherwise, updates the existing group's `name`, `icon`, and ordered `dict_ids[0..dict_count]`.
/// Returns a JSON object describing the saved group, or NULL on error.
char* thedict_save_group(
    TheDictLibrary* lib,
    const char* group_id,
    const char* name,
    const char* icon,
    const char* const* dict_ids,
    size_t dict_count,
    char** err_out
);

/// Delete a dictionary group (does not remove its dictionaries). Returns 0 on success.
int32_t thedict_delete_group(
    TheDictLibrary* lib,
    const char* group_id,
    char** err_out
);

/// Reorder dictionary groups according to `group_ids[0..count]`. Returns 0 on success.
int32_t thedict_set_group_order(
    TheDictLibrary* lib,
    const char* const* group_ids,
    size_t count,
    char** err_out
);

// --- Search & Lookup ---

/// Progress callback invoked while building a full-text body index.
/// `current` / `total` track aggregate articles indexed; `dict_id` is the dictionary currently being indexed.
typedef void (*TheDictProgressCallback)(
    uint64_t current,
    uint64_t total,
    const char* dict_id,
    void* user_data
);

/// Prefix/exact, lemma, fallback, or wildcard search across dictionaries.
/// `dict_id_filter`:
///   - NULL/empty: all enabled dictionaries in global order
///   - `"group:<group_id>"`: all dictionaries in that group (including globally disabled ones), in group order
///   - `"<dict_id>"`: a single dictionary
/// Queries containing `*` (0+ characters) or `?` (1 Unicode codepoint) automatically use wildcard mode.
/// Returns JSON array:
/// `[{"word":"...","norm_key":"...","dict_id":"...","dict_title":"...","article_id":123,"snippet":"...","exact":true,"lemma_for":"..."}]`
char* thedict_search(
    TheDictLibrary* lib,
    const char* query,
    const char* dict_id_filter,
    uint32_t limit,
    char** err_out
);

/// Extended search accepting optional platform-suggested lemmas (e.g. from Apple `NLTagger(.lemma)`).
char* thedict_search_ex(
    TheDictLibrary* lib,
    const char* query,
    const char* dict_id_filter,
    uint32_t limit,
    const char* const* extra_lemmas,
    size_t extra_lemma_count,
    char** err_out
);

/// Full-text search inside article bodies across enabled dictionaries (or a single dictionary)
/// that have a built `articles_fts` index.
/// Returns JSON array:
/// `[{"word":"...","norm_key":"...","dict_id":"...","dict_title":"...","article_id":123,"snippet":"...","snippet_html":"...<mark>...</mark>...","exact":false,"match_tier":"body"}]`
char* thedict_search_fulltext(
    TheDictLibrary* lib,
    const char* query,
    const char* dict_id_filter,
    uint32_t limit,
    char** err_out
);

/// Deterministically pick a random rich headword entry using `seed` (O(log N) lookup).
/// `dict_id_filter` follows the same scope rules as `thedict_search` (NULL/empty, `"group:<id>"`, or `"<dict_id>"`).
/// Returns a JSON object:
/// `{"word":"...","norm_key":"...","dict_id":"...","dict_title":"...","dict_short_title":"...","article_id":123,"snippet":"..."}`
/// or `"null"` when no matching dictionary contains entries.
char* thedict_random_entry(
    TheDictLibrary* lib,
    const char* dict_id_filter,
    uint64_t seed,
    char** err_out
);

/// Build the FTS5 body index in-place for unindexed matching dictionaries
/// (a single dictionary if `dict_id` is non-NULL/non-empty, or all enabled dictionaries if NULL/empty).
/// Already-indexed dictionaries are skipped. `progress_cb` may be NULL.
/// Returns 0 on success, -1 on error.
int32_t thedict_build_fulltext_index(
    TheDictLibrary* lib,
    const char* dict_id,
    TheDictProgressCallback progress_cb,
    void* user_data,
    char** err_out
);

/// Drop the FTS5 body index for `dict_id` and reclaim disk space via VACUUM.
/// Returns 0 on success, -1 on error.
int32_t thedict_drop_fulltext_index(
    TheDictLibrary* lib,
    const char* dict_id,
    char** err_out
);

/// Look up `query` and render matching articles into self-contained HTML5 for WebView display.
/// `dict_id_filter` follows the same scope rules as `thedict_search` (NULL/empty, `"group:<id>"`, or `"<dict_id>"`).
/// Returns JSON:
/// `{"query":"...","found":true,"resolved_lemmas":[],"also_lemmas":[],"entries":[{"dict_id":"...","dict_title":"...","headword":"...","article_id":123,"snippet":"...","bookmarked":false,"lemma_for":"..."}],"sections":[...],"html":"<!doctype html>..."}`
char* thedict_lookup_html(
    TheDictLibrary* lib,
    const char* query,
    const char* dict_id_filter,
    int32_t theme,
    float font_scale,
    char** err_out
);

/// Extended lookup accepting optional platform-suggested lemmas (e.g. from Apple `NLTagger(.lemma)`).
char* thedict_lookup_html_ex(
    TheDictLibrary* lib,
    const char* query,
    const char* dict_id_filter,
    int32_t theme,
    float font_scale,
    const char* const* extra_lemmas,
    size_t extra_lemma_count,
    char** err_out
);

/// Render a specific article by `dict_id` and `article_id` into self-contained HTML5.
/// Returns JSON matching `thedict_lookup_html`.
char* thedict_render_article_html(
    TheDictLibrary* lib,
    const char* dict_id,
    int64_t article_id,
    const char* headword,
    int32_t theme,
    float font_scale,
    char** err_out
);

/// Fetch a raw binary resource (CSS, image, font, audio) stored inside a dictionary.
/// Returns 0 on success (caller frees `*data_out` via `thedict_free_bytes` and `*mime_out` via `thedict_free_string`),
/// 1 if not found, or -1 on error.
int32_t thedict_get_resource(
    TheDictLibrary* lib,
    const char* dict_id,
    const char* resource_path,
    uint8_t** data_out,
    size_t* len_out,
    char** mime_out,
    char** err_out
);

// --- History & Bookmarks ---

/// Record a lookup in search history. Returns 0 on success.
int32_t thedict_add_history(
    TheDictLibrary* lib,
    const char* word,
    const char* dict_id,
    char** err_out
);

/// List recent search history entries as a JSON array.
char* thedict_list_history(TheDictLibrary* lib, uint32_t limit, char** err_out);

/// List search history with sorting (`TheDictHistorySort`) and minimum `lookup_count` filter.
/// Returns JSON array: `[{"word":"...","norm_key":"...","dict_id":"...","looked_up_at":123,"lookup_count":4}]`
char* thedict_list_history_ex(
    TheDictLibrary* lib,
    int32_t sort_mode,
    uint32_t min_count,
    uint32_t limit,
    char** err_out
);

/// Soft-delete a single history entry by `norm_key` (records a tombstone for sync). Returns 0 on success.
int32_t thedict_delete_history_item(
    TheDictLibrary* lib,
    const char* norm_key,
    char** err_out
);

/// Clear all search history (soft-deletes active entries with tombstones). Returns 0 on success.
int32_t thedict_clear_history(TheDictLibrary* lib, char** err_out);

/// Toggle a bookmark for `(word, dict_id)`.
/// Returns 1 if bookmarked, 0 if removed, -1 on error.
int32_t thedict_toggle_bookmark(
    TheDictLibrary* lib,
    const char* word,
    const char* dict_id,
    const char* snippet,
    char** err_out
);

/// Create or update a bookmark with optional `note` and `collection` without toggling it off.
/// Returns 0 on success.
int32_t thedict_save_bookmark(
    TheDictLibrary* lib,
    const char* word,
    const char* dict_id,
    const char* snippet,
    const char* note,
    const char* collection,
    char** err_out
);

/// List bookmarks as a JSON array (includes `note`, `collection`, `updated_at`).
char* thedict_list_bookmarks(TheDictLibrary* lib, uint32_t limit, char** err_out);

/// List bookmarks filtered by optional `collection_filter`:
///   - NULL: all active bookmarks
///   - `""`: uncategorized bookmarks only
///   - `"IELTS"`: bookmarks in that collection
char* thedict_list_bookmarks_ex(
    TheDictLibrary* lib,
    const char* collection_filter,
    uint32_t limit,
    char** err_out
);

/// List distinct non-empty bookmark collections with counts:
/// `[{"name":"IELTS","count":12}]`
char* thedict_list_bookmark_collections(TheDictLibrary* lib, char** err_out);

// --- Cross-Device Sync ---

/// Export history, bookmarks, and dictionary groups modified since `since_ts` (0 = full snapshot),
/// including soft-delete tombstones (`deleted_at > 0`).
/// Returns JSON: `{"schema_version":1,"exported_at":...,"history":[...],"bookmarks":[...],"groups":[...]}`
char* thedict_export_sync_state(
    TheDictLibrary* lib,
    int64_t since_ts,
    char** err_out
);

/// Deterministically merge a remote sync payload JSON (full or partial) into `library.db`
/// in a single transaction (LWW timestamps, `max(lookup_count)`, tombstone resolution).
/// Returns JSON summary: `{"history_merged":N,"bookmarks_merged":M,"groups_merged":K}`
char* thedict_merge_sync_state(
    TheDictLibrary* lib,
    const char* payload_json,
    char** err_out
);

#ifdef __cplusplus
}
#endif

#endif // THEDICT_H
