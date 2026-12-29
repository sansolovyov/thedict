const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("text.zig");

pub const MAX_PRONUNCIATIONS: usize = 2;
pub const MAX_AUDIO_URLS: usize = 4;

pub const PronunciationItem = struct {
    ipa: []u8,
    label: ?[]u8 = null,
    respelling: ?[]u8 = null,

    pub fn deinit(self: *PronunciationItem, allocator: Allocator) void {
        allocator.free(self.ipa);
        if (self.label) |l| allocator.free(l);
        if (self.respelling) |r| allocator.free(r);
        self.* = undefined;
    }
};

pub const PronunciationInfo = struct {
    items: []PronunciationItem,
    audio_urls: [][]u8,

    pub fn deinit(self: *PronunciationInfo, allocator: Allocator) void {
        for (self.items) |*item| item.deinit(allocator);
        allocator.free(self.items);
        for (self.audio_urls) |u| allocator.free(u);
        allocator.free(self.audio_urls);
        self.* = undefined;
    }
};

/// Normalize a dictionary language label (e.g. DSL `"English"`, `"Ukrainian"`, or BCP-47 `"en-US"`)
/// into a lowercase BCP-47 code (e.g. `"en"`, `"uk"`, `"en-us"`). Returns `""` if unknown.
pub fn normalizeLanguageCode(raw: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n\"'");
    if (trimmed.len == 0) return "";

    const Mapping = struct { name: []const u8, code: []const u8 };
    const table = [_]Mapping{
        .{ .name = "english", .code = "en" },
        .{ .name = "en", .code = "en" },
        .{ .name = "en-us", .code = "en-US" },
        .{ .name = "en_us", .code = "en-US" },
        .{ .name = "en-gb", .code = "en-GB" },
        .{ .name = "en_gb", .code = "en-GB" },
        .{ .name = "ukrainian", .code = "uk" },
        .{ .name = "uk", .code = "uk" },
        .{ .name = "uk-ua", .code = "uk-UA" },
        .{ .name = "german", .code = "de" },
        .{ .name = "deutsch", .code = "de" },
        .{ .name = "de", .code = "de" },
        .{ .name = "de-de", .code = "de-DE" },
        .{ .name = "french", .code = "fr" },
        .{ .name = "français", .code = "fr" },
        .{ .name = "fr", .code = "fr" },
        .{ .name = "fr-fr", .code = "fr-FR" },
        .{ .name = "spanish", .code = "es" },
        .{ .name = "español", .code = "es" },
        .{ .name = "es", .code = "es" },
        .{ .name = "es-es", .code = "es-ES" },
        .{ .name = "italian", .code = "it" },
        .{ .name = "italiano", .code = "it" },
        .{ .name = "it", .code = "it" },
        .{ .name = "polish", .code = "pl" },
        .{ .name = "polski", .code = "pl" },
        .{ .name = "pl", .code = "pl" },
        .{ .name = "czech", .code = "cs" },
        .{ .name = "cs", .code = "cs" },
        .{ .name = "portuguese", .code = "pt" },
        .{ .name = "pt", .code = "pt" },
        .{ .name = "pt-br", .code = "pt-BR" },
        .{ .name = "pt-pt", .code = "pt-PT" },
        .{ .name = "dutch", .code = "nl" },
        .{ .name = "nl", .code = "nl" },
        .{ .name = "japanese", .code = "ja" },
        .{ .name = "ja", .code = "ja" },
        .{ .name = "chinese", .code = "zh" },
        .{ .name = "chineseprc", .code = "zh-CN" },
        .{ .name = "zh", .code = "zh" },
        .{ .name = "zh-cn", .code = "zh-CN" },
        .{ .name = "zh-tw", .code = "zh-TW" },
        .{ .name = "korean", .code = "ko" },
        .{ .name = "ko", .code = "ko" },
        .{ .name = "arabic", .code = "ar" },
        .{ .name = "ar", .code = "ar" },
        .{ .name = "turkish", .code = "tr" },
        .{ .name = "tr", .code = "tr" },
        .{ .name = "greek", .code = "el" },
        .{ .name = "el", .code = "el" },
        .{ .name = "swedish", .code = "sv" },
        .{ .name = "sv", .code = "sv" },
        .{ .name = "norwegian", .code = "nb" },
        .{ .name = "nb", .code = "nb" },
        .{ .name = "finnish", .code = "fi" },
        .{ .name = "fi", .code = "fi" },
        .{ .name = "danish", .code = "da" },
        .{ .name = "da", .code = "da" },
        .{ .name = "hungarian", .code = "hu" },
        .{ .name = "hu", .code = "hu" },
        .{ .name = "romanian", .code = "ro" },
        .{ .name = "ro", .code = "ro" },
        .{ .name = "slovak", .code = "sk" },
        .{ .name = "sk", .code = "sk" },
        .{ .name = "croatian", .code = "hr" },
        .{ .name = "hr", .code = "hr" },
        .{ .name = "bulgarian", .code = "bg" },
        .{ .name = "bg", .code = "bg" },
        .{ .name = "hebrew", .code = "he" },
        .{ .name = "he", .code = "he" },
        .{ .name = "hindi", .code = "hi" },
        .{ .name = "hi", .code = "hi" },
        .{ .name = "russian", .code = "ru" },
        .{ .name = "ru", .code = "ru" },
        .{ .name = "latin", .code = "la" },
        .{ .name = "la", .code = "la" },
    };

    for (table) |m| {
        if (std.ascii.eqlIgnoreCase(trimmed, m.name)) return m.code;
    }

    // Handle DSL variants like "English (US)" or "GermanNewSpelling"
    if (text.startsWithIgnoreCase(trimmed, "english")) {
        if (text.indexOfIgnoreCasePos(trimmed, 0, "uk") != null or
            text.indexOfIgnoreCasePos(trimmed, 0, "brit") != null)
        {
            return "en-GB";
        }
        if (text.indexOfIgnoreCasePos(trimmed, 0, "us") != null or
            text.indexOfIgnoreCasePos(trimmed, 0, "amer") != null)
        {
            return "en-US";
        }
        return "en";
    }
    if (text.startsWithIgnoreCase(trimmed, "german")) return "de";
    if (text.startsWithIgnoreCase(trimmed, "french")) return "fr";
    if (text.startsWithIgnoreCase(trimmed, "spanish")) return "es";
    if (text.startsWithIgnoreCase(trimmed, "ukrainian")) return "uk";
    if (text.startsWithIgnoreCase(trimmed, "chinese")) return "zh";
    if (text.startsWithIgnoreCase(trimmed, "portuguese")) return "pt";

    return "";
}

pub fn isEnglishLanguage(lang_hint: []const u8) bool {
    const code = normalizeLanguageCode(lang_hint);
    return code.len >= 2 and std.ascii.eqlIgnoreCase(code[0..2], "en");
}

pub fn isAudioResourcePath(url: []const u8) bool {
    var path = url;
    if (std.mem.indexOfAny(u8, path, "?#")) |idx| path = path[0..idx];
    const exts = [_][]const u8{
        ".mp3", ".wav", ".m4a", ".aac", ".caf", ".aiff", ".ogg", ".spx",
    };
    for (exts) |ext| {
        if (text.endsWithIgnoreCase(path, ext)) return true;
    }
    return false;
}

/// Extract primary IPA/phonetic transcriptions and `thedict-res://` audio URLs from cleaned article HTML.
pub fn extractFromHtml(
    allocator: Allocator,
    cleaned_html: []const u8,
    lang_hint: []const u8,
) !PronunciationInfo {
    var items: std.ArrayList(PronunciationItem) = .empty;
    errdefer {
        for (items.items) |*it| it.deinit(allocator);
        items.deinit(allocator);
    }

    var audio_urls: std.ArrayList([]u8) = .empty;
    errdefer {
        for (audio_urls.items) |u| allocator.free(u);
        audio_urls.deinit(allocator);
    }

    const normalized_lang = normalizeLanguageCode(lang_hint);
    const allow_english_respell = isEnglishLanguage(normalized_lang) or normalized_lang.len == 0;

    var i: usize = 0;
    while (i < cleaned_html.len) {
        if (cleaned_html[i] != '<') {
            i += 1;
            continue;
        }
        if (std.mem.startsWith(u8, cleaned_html[i..], "<!--")) {
            const end_c = std.mem.indexOfPos(u8, cleaned_html, i + 4, "-->") orelse break;
            i = end_c + 3;
            continue;
        }
        const gt = findTagEnd(cleaned_html, i + 1) orelse break;
        const tag = cleaned_html[i + 1 .. gt];
        if (tag.len == 0 or tag[0] == '/' or tag[0] == '!' or tag[0] == '?') {
            i = gt + 1;
            continue;
        }

        const tag_name = getTagName(tag);

        // 1. Check for audio URLs on <a>, <audio>, <source>
        if (audio_urls.items.len < MAX_AUDIO_URLS) {
            if (std.ascii.eqlIgnoreCase(tag_name, "a")) {
                if (getAttrValue(tag, "href")) |href| {
                    if (text.startsWithIgnoreCase(href, "thedict-res://") and isAudioResourcePath(href)) {
                        try appendUniqueString(allocator, &audio_urls, href);
                    }
                }
            } else if (std.ascii.eqlIgnoreCase(tag_name, "audio") or std.ascii.eqlIgnoreCase(tag_name, "source")) {
                if (getAttrValue(tag, "src")) |src| {
                    if (text.startsWithIgnoreCase(src, "thedict-res://") and isAudioResourcePath(src)) {
                        try appendUniqueString(allocator, &audio_urls, src);
                    }
                }
            }
        }

        // 2. Check for phonetic/IPA class elements
        if (items.items.len < MAX_PRONUNCIATIONS and tagHasPhoneticClass(tag)) {
            if (findMatchingClose(cleaned_html, gt + 1, tag_name)) |close_pos| {
                const inner = cleaned_html[gt + 1 .. close_pos];
                const plain = try stripHtmlAndUnescape(allocator, inner);
                defer allocator.free(plain);

                const cleaned_ipa = cleanPhoneticText(plain);
                if (isPlausiblePhonetic(cleaned_ipa)) {
                    var dup = false;
                    for (items.items) |existing| {
                        if (std.mem.eql(u8, existing.ipa, cleaned_ipa)) {
                            dup = true;
                            break;
                        }
                    }
                    if (!dup) {
                        const label_opt = detectAccentLabel(cleaned_html, i, plain);
                        const ipa_copy = try allocator.dupe(u8, cleaned_ipa);
                        errdefer allocator.free(ipa_copy);
                        const label_copy: ?[]u8 = if (label_opt) |lbl| try allocator.dupe(u8, lbl) else null;
                        errdefer if (label_copy) |lc| allocator.free(lc);

                        var respelling: ?[]u8 = null;
                        if (allow_english_respell) {
                            // If lang is unknown, require at least one genuine IPA symbol to avoid
                            // false respelling on plain ASCII abbreviations.
                            if (isEnglishLanguage(normalized_lang) or containsIpaMarker(cleaned_ipa)) {
                                respelling = try englishIpaToRespelling(allocator, cleaned_ipa);
                            }
                        }

                        try items.append(allocator, .{
                            .ipa = ipa_copy,
                            .label = label_copy,
                            .respelling = respelling,
                        });
                    }
                }
                i = close_pos;
                continue;
            }
        }

        i = gt + 1;
    }

    return .{
        .items = try items.toOwnedSlice(allocator),
        .audio_urls = try audio_urls.toOwnedSlice(allocator),
    };
}

/// Convert an English IPA string (e.g. `/ˌsɛr.ənˈdɪp.ɪ.ti/` or `[kæt]`) into an intuitive
/// syllable-broken respelling with primary stress in UPPERCASE (e.g. `seh-ruhn-DIP-ih-tee`).
/// Returns `null` if the input cannot be meaningfully respelled.
pub fn englishIpaToRespelling(allocator: Allocator, raw_ipa: []const u8) !?[]u8 {
    // Strip outer delimiters `/.../ ` or `[...]`
    var s = std.mem.trim(u8, raw_ipa, " \t\r\n");
    if (s.len >= 2 and ((s[0] == '/' and s[s.len - 1] == '/') or (s[0] == '[' and s[s.len - 1] == ']'))) {
        s = std.mem.trim(u8, s[1 .. s.len - 1], " \t\r\n");
    }
    if (s.len == 0 or s.len > 96) return null;

    // Decode into codepoints
    var cps: std.ArrayList(u21) = .empty;
    defer cps.deinit(allocator);
    var view = std.unicode.Utf8View.init(s) catch return null;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        // Ignore combining tie-bar / diacritics we don't need
        if (cp == 0x0361 or cp == 0x035C or cp == 0x02D1 or cp == 0x02B0) continue;
        try cps.append(allocator, cp);
    }
    if (cps.items.len == 0) return null;

    // Split into syllables at `.`, `ˈ`, `ˌ`, `-`, and spaces
    const Syllable = struct {
        text: []u8,
        stressed: bool,
        word_break_before: bool,
    };

    var syllables: std.ArrayList(Syllable) = .empty;
    defer {
        for (syllables.items) |syl| allocator.free(syl.text);
        syllables.deinit(allocator);
    }

    var cur_buf: std.ArrayList(u8) = .empty;
    defer cur_buf.deinit(allocator);
    var cur_stressed = false;
    var word_break_before = false;
    var mapped_any = false;

    var idx: usize = 0;
    while (idx < cps.items.len) {
        const cp = cps.items[idx];

        if (cp == '.' or cp == '-' or cp == ' ' or cp == 0x02C8 or cp == 0x02CC) {
            if (cur_buf.items.len > 0) {
                try syllables.append(allocator, .{
                    .text = try cur_buf.toOwnedSlice(allocator),
                    .stressed = cur_stressed,
                    .word_break_before = word_break_before,
                });
                cur_stressed = false;
                word_break_before = false;
            }
            if (cp == 0x02C8) { // ˈ primary stress
                cur_stressed = true;
            } else if (cp == 0x02CC) { // ˌ secondary stress
                cur_stressed = false;
            } else if (cp == ' ') {
                word_break_before = true;
            }
            idx += 1;
            continue;
        }

        // Skip parentheses (optional sounds like (r))
        if (cp == '(' or cp == ')') {
            idx += 1;
            continue;
        }

        const next: u21 = if (idx + 1 < cps.items.len) cps.items[idx + 1] else 0;
        const is_end_of_word = (idx + 1 == cps.items.len) or
            next == ' ' or next == '.' or next == '-' or next == 0x02C8 or next == 0x02CC;

        // 2-codepoint diphthongs, affricates, and long vowels
        const pair_res = mapIpaPair(cp, next);
        if (pair_res) |rep| {
            try cur_buf.appendSlice(allocator, rep);
            mapped_any = true;
            idx += 2;
            continue;
        }

        // Single codepoint mapping
        if (mapIpaSingle(cp, is_end_of_word, next)) |rep| {
            try cur_buf.appendSlice(allocator, rep);
            mapped_any = true;
            idx += 1;
            continue;
        }

        // Skip unknown punctuation/length marks
        idx += 1;
    }

    if (cur_buf.items.len > 0) {
        try syllables.append(allocator, .{
            .text = try cur_buf.toOwnedSlice(allocator),
            .stressed = cur_stressed,
            .word_break_before = word_break_before,
        });
    }

    if (!mapped_any or syllables.items.len == 0) return null;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    for (syllables.items, 0..) |syl, si| {
        if (si > 0) {
            try out.append(allocator, if (syl.word_break_before) ' ' else '-');
        }
        if (syl.stressed) {
            for (syl.text) |c| {
                try out.append(allocator, std.ascii.toUpper(c));
            }
        } else {
            try out.appendSlice(allocator, syl.text);
        }
    }

    if (out.items.len == 0) return null;
    return try out.toOwnedSlice(allocator);
}

fn mapIpaPair(a: u21, b: u21) ?[]const u8 {
    // Affricates
    if (a == 't' and b == 0x0283) return "ch"; // tʃ
    if (a == 'd' and b == 0x0292) return "j"; // dʒ

    // Long vowels (with ː U+02D0 or ':')
    if (b == 0x02D0 or b == ':') {
        return switch (a) {
            'i' => "ee", // iː
            'u' => "oo", // uː
            0x0251, 'a' => "ah", // ɑː
            0x0254 => "aw", // ɔː
            0x025C, 0x0259 => "ur", // ɜː
            else => null,
        };
    }

    // Diphthongs
    if (a == 'e' and (b == 0x026A or b == 'i')) return "ay"; // eɪ
    if ((a == 'a' or a == 0x0251) and (b == 0x026A or b == 'i')) return "eye"; // aɪ
    if (a == 0x0254 and (b == 0x026A or b == 'i')) return "oy"; // ɔɪ
    if ((a == 'a' or a == 0x0251) and (b == 0x028A or b == 'u')) return "ow"; // aʊ
    if ((a == 'o' or a == 0x0259) and (b == 0x028A or b == 'u')) return "oh"; // oʊ / əʊ
    if (a == 0x026A and b == 0x0259) return "eer"; // ɪə
    if ((a == 'e' or a == 0x025B) and b == 0x0259) return "air"; // eə / ɛə
    if (a == 0x028A and b == 0x0259) return "oor"; // ʊə

    return null;
}

fn mapIpaSingle(cp: u21, is_end: bool, next: u21) ?[]const u8 {
    return switch (cp) {
        // Vowels
        'i' => if (is_end) "ee" else "ee",
        0x026A => if (!is_end and isIpaConsonant(next)) "i" else "ih", // ɪ: closed syllable "DIP", open "ih"
        'e', 0x025B => "eh", // e / ɛ
        0x00E6 => "a", // æ
        0x0251, 'a' => "ah", // ɑ
        0x0252 => "o", // ɒ
        0x0254 => "aw", // ɔ
        'o' => "oh",
        0x028A => "uu", // ʊ
        'u' => "oo",
        0x028C => "uh", // ʌ
        0x0259 => "uh", // ə
        0x025A => "er", // ɚ
        0x025C, 0x025D => "ur", // ɜ / ɝ
        // Consonants
        'p' => "p",
        'b' => "b",
        't' => "t",
        'd' => "d",
        'k' => "k",
        'g', 0x0261 => "g", // ɡ
        'f' => "f",
        'v' => "v",
        0x03B8 => "th", // θ
        0x00F0 => "th", // ð
        's' => "s",
        'z' => "z",
        0x0283 => "sh", // ʃ
        0x0292 => "zh", // ʒ
        'h' => "h",
        'm' => "m",
        'n' => "n",
        0x014B => "ng", // ŋ
        'l', 0x026B => "l", // l / ɫ
        'r', 0x0279, 0x027E => "r", // r / ɹ / ɾ
        'w', 0x028D => "w",
        'j' => "y",
        else => null,
    };
}

fn isIpaConsonant(cp: u21) bool {
    return switch (cp) {
        'p', 'b', 't', 'd', 'k', 'g', 0x0261, 'f', 'v', 0x03B8, 0x00F0, 's', 'z',
        0x0283, 0x0292, 'h', 'm', 'n', 0x014B, 'l', 0x026B, 'r', 0x0279, 0x027E, 'w', 0x028D, 'j',
        => true,
        else => false,
    };
}

/// Write HTML for a syllable breakdown with stressed syllables highlighted.
/// Uses `respelling` if available, otherwise highlights `ˈ` stressed segment in `ipa`.
pub fn writeBreakdownHtml(w: anytype, ipa: []const u8, respelling: ?[]const u8) !void {
    if (respelling) |resp| {
        var it = std.mem.splitScalar(u8, resp, '-');
        var first = true;
        while (it.next()) |part| {
            if (!first) try w.writeAll("<span class=\"td-pron-dot\">·</span>");
            first = false;
            var all_upper = part.len > 0;
            for (part) |c| {
                if (std.ascii.isAlphabetic(c) and !std.ascii.isUpper(c)) {
                    all_upper = false;
                    break;
                }
            }
            if (all_upper) {
                try w.writeAll("<span class=\"td-pron-stress\">");
                try text.writeHtmlEscaped(w, part);
                try w.writeAll("</span>");
            } else {
                try w.writeAll("<span class=\"td-pron-syl\">");
                try text.writeHtmlEscaped(w, part);
                try w.writeAll("</span>");
            }
        }
        return;
    }

    // Fallback for non-English IPA: highlight the primary-stress marker `ˈ` syllable
    var s = std.mem.trim(u8, ipa, " \t\r\n");
    if (s.len >= 2 and ((s[0] == '/' and s[s.len - 1] == '/') or (s[0] == '[' and s[s.len - 1] == ']'))) {
        s = s[1 .. s.len - 1];
    }
    const stress_mark = "ˈ";
    if (std.mem.indexOf(u8, s, stress_mark)) |pos| {
        try text.writeHtmlEscaped(w, s[0..pos]);
        const after = s[pos + stress_mark.len ..];
        var end = after.len;
        if (std.mem.indexOfAny(u8, after, ". ")) |sep| {
            end = sep;
        }
        try w.writeAll("<span class=\"td-pron-stress\">");
        try text.writeHtmlEscaped(w, stress_mark);
        try text.writeHtmlEscaped(w, after[0..end]);
        try w.writeAll("</span>");
        if (end < after.len) {
            try text.writeHtmlEscaped(w, after[end..]);
        }
    } else {
        try text.writeHtmlEscaped(w, s);
    }
}

// --- Internal HTML Scanning Helpers ---

fn appendUniqueString(allocator: Allocator, list: *std.ArrayList([]u8), val: []const u8) !void {
    for (list.items) |existing| {
        if (std.mem.eql(u8, existing, val)) return;
    }
    try list.append(allocator, try allocator.dupe(u8, val));
}

fn findTagEnd(html: []const u8, start: usize) ?usize {
    var j = start;
    var quote: u8 = 0;
    while (j < html.len) : (j += 1) {
        const c = html[j];
        if (quote != 0) {
            if (c == quote) quote = 0;
        } else if (c == '"' or c == '\'') {
            quote = c;
        } else if (c == '>') {
            return j;
        }
    }
    return null;
}

fn getTagName(tag: []const u8) []const u8 {
    var i: usize = 0;
    while (i < tag.len and !isHtmlSpace(tag[i]) and tag[i] != '/') : (i += 1) {}
    return tag[0..i];
}

fn getAttrValue(tag: []const u8, wanted: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < tag.len and !isHtmlSpace(tag[i]) and tag[i] != '/') : (i += 1) {}

    while (i < tag.len) {
        while (i < tag.len and (isHtmlSpace(tag[i]) or tag[i] == '/')) : (i += 1) {}
        if (i >= tag.len) break;

        const name_start = i;
        while (i < tag.len and !isHtmlSpace(tag[i]) and tag[i] != '=' and tag[i] != '/') : (i += 1) {}
        const attr_name = tag[name_start..i];

        while (i < tag.len and isHtmlSpace(tag[i])) : (i += 1) {}
        if (i >= tag.len or tag[i] != '=') continue;
        i += 1;
        while (i < tag.len and isHtmlSpace(tag[i])) : (i += 1) {}
        if (i >= tag.len) break;

        var val_start = i;
        var val_end = i;
        if (tag[i] == '"' or tag[i] == '\'') {
            const quote = tag[i];
            i += 1;
            val_start = i;
            while (i < tag.len and tag[i] != quote) : (i += 1) {}
            val_end = i;
            if (i < tag.len) i += 1;
        } else {
            val_start = i;
            while (i < tag.len and !isHtmlSpace(tag[i])) : (i += 1) {
                if (tag[i] == '/' and i + 1 == tag.len) break;
            }
            val_end = i;
        }

        if (std.ascii.eqlIgnoreCase(attr_name, wanted)) {
            return std.mem.trim(u8, tag[val_start..val_end], " \t\r\n");
        }
    }
    return null;
}

fn tagHasPhoneticClass(tag: []const u8) bool {
    const cls_attr = getAttrValue(tag, "class") orelse return false;
    var it = std.mem.tokenizeAny(u8, cls_attr, " \t\r\n");
    const phonetic_classes = [_][]const u8{
        "sd-phonetic", "dsl-t", "pron", "ipa", "phonetic", "tr", "transcription",
    };
    while (it.next()) |cls| {
        for (phonetic_classes) |pc| {
            if (std.ascii.eqlIgnoreCase(cls, pc)) return true;
        }
    }
    return false;
}

fn findMatchingClose(html: []const u8, start: usize, tag_name: []const u8) ?usize {
    var depth: usize = 1;
    var i = start;
    const limit = @min(html.len, start + 512);
    while (i < limit) {
        if (html[i] == '<') {
            const gt = findTagEnd(html, i + 1) orelse return null;
            const inner_tag = html[i + 1 .. gt];
            if (inner_tag.len > 0 and inner_tag[0] == '/') {
                const close_name = getTagName(inner_tag[1..]);
                if (std.ascii.eqlIgnoreCase(close_name, tag_name)) {
                    depth -= 1;
                    if (depth == 0) return i;
                }
            } else if (inner_tag.len > 0 and inner_tag[0] != '!' and inner_tag[0] != '?') {
                const open_name = getTagName(inner_tag);
                if (std.ascii.eqlIgnoreCase(open_name, tag_name) and inner_tag[inner_tag.len - 1] != '/') {
                    depth += 1;
                }
            }
            i = gt + 1;
            continue;
        }
        i += 1;
    }
    return null;
}

fn stripHtmlAndUnescape(allocator: Allocator, html: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < html.len) {
        if (html[i] == '<') {
            const gt = findTagEnd(html, i + 1) orelse break;
            i = gt + 1;
            continue;
        }
        if (html[i] == '&') {
            if (std.mem.startsWith(u8, html[i..], "&amp;")) {
                try out.append(allocator, '&');
                i += 5;
                continue;
            } else if (std.mem.startsWith(u8, html[i..], "&lt;")) {
                try out.append(allocator, '<');
                i += 4;
                continue;
            } else if (std.mem.startsWith(u8, html[i..], "&gt;")) {
                try out.append(allocator, '>');
                i += 4;
                continue;
            } else if (std.mem.startsWith(u8, html[i..], "&quot;")) {
                try out.append(allocator, '"');
                i += 6;
                continue;
            } else if (std.mem.startsWith(u8, html[i..], "&#39;")) {
                try out.append(allocator, '\'');
                i += 5;
                continue;
            } else if (std.mem.startsWith(u8, html[i..], "&nbsp;")) {
                try out.append(allocator, ' ');
                i += 6;
                continue;
            }
        }
        try out.append(allocator, html[i]);
        i += 1;
    }
    return try out.toOwnedSlice(allocator);
}

fn cleanPhoneticText(raw: []const u8) []const u8 {
    return std.mem.trim(u8, raw, " \t\r\n,;");
}

fn isPlausiblePhonetic(s: []const u8) bool {
    if (s.len == 0 or s.len > 80) return false;
    // Reject obvious sentences with too many spaces
    var spaces: usize = 0;
    for (s) |c| {
        if (c == ' ') spaces += 1;
    }
    if (spaces > 4) return false;
    // Must contain at least one letter or non-ASCII UTF-8 byte
    for (s) |c| {
        if (std.ascii.isAlphabetic(c) or c >= 0x80) return true;
    }
    return false;
}

fn containsIpaMarker(s: []const u8) bool {
    if (s.len >= 2 and ((s[0] == '/' and s[s.len - 1] == '/') or (s[0] == '[' and s[s.len - 1] == ']'))) {
        // Check for at least one IPA-specific Unicode codepoint (stress, vowel, length mark)
        var view = std.unicode.Utf8View.init(s) catch return false;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            if (cp == 0x02C8 or cp == 0x02CC or cp == 0x02D0 or
                (cp >= 0x0250 and cp <= 0x02AF) or cp == 0x00E6 or cp == 0x03B8 or cp == 0x00F0 or cp == 0x014B)
            {
                return true;
            }
        }
    }
    return false;
}

fn detectAccentLabel(html: []const u8, tag_pos: usize, inner_plain: []const u8) ?[]const u8 {
    if (text.indexOfIgnoreCasePos(inner_plain, 0, "UK") != null or
        text.indexOfIgnoreCasePos(inner_plain, 0, "BrE") != null)
    {
        return "UK";
    }
    if (text.indexOfIgnoreCasePos(inner_plain, 0, "US") != null or
        text.indexOfIgnoreCasePos(inner_plain, 0, "AmE") != null)
    {
        return "US";
    }
    const lookback_start = if (tag_pos > 32) tag_pos - 32 else 0;
    const before = html[lookback_start..tag_pos];
    if (text.indexOfIgnoreCasePos(before, 0, "BrE") != null or
        text.indexOfIgnoreCasePos(before, 0, "UK") != null)
    {
        return "UK";
    }
    if (text.indexOfIgnoreCasePos(before, 0, "AmE") != null or
        text.indexOfIgnoreCasePos(before, 0, "US") != null)
    {
        return "US";
    }
    return null;
}

fn isHtmlSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

// --- Unit Tests ---

test "normalizeLanguageCode maps DSL and BCP-47 names" {
    try std.testing.expectEqualStrings("en", normalizeLanguageCode("English"));
    try std.testing.expectEqualStrings("en-US", normalizeLanguageCode("English (US)"));
    try std.testing.expectEqualStrings("en-GB", normalizeLanguageCode("en-GB"));
    try std.testing.expectEqualStrings("uk", normalizeLanguageCode("Ukrainian"));
    try std.testing.expectEqualStrings("de", normalizeLanguageCode("GermanNewSpelling"));
    try std.testing.expectEqualStrings("fr", normalizeLanguageCode("French"));
    try std.testing.expectEqualStrings("ja", normalizeLanguageCode("Japanese"));
    try std.testing.expectEqualStrings("", normalizeLanguageCode("UnknownLang"));
    try std.testing.expect(isEnglishLanguage("English"));
    try std.testing.expect(isEnglishLanguage("en-GB"));
    try std.testing.expect(!isEnglishLanguage("Ukrainian"));
}

test "englishIpaToRespelling converts English IPA with syllable breakdown and stress" {
    const gpa = std.testing.allocator;

    const r1 = (try englishIpaToRespelling(gpa, "/ˌsɛr.ənˈdɪp.ɪ.ti/")).?;
    defer gpa.free(r1);
    try std.testing.expectEqualStrings("sehr-uhn-DIP-ih-tee", r1);

    const r2 = (try englishIpaToRespelling(gpa, "[ˈkæt]")).?;
    defer gpa.free(r2);
    try std.testing.expectEqualStrings("KAT", r2);

    const r3 = (try englishIpaToRespelling(gpa, "/θruː/")).?;
    defer gpa.free(r3);
    try std.testing.expectEqualStrings("throo", r3);

    const r4 = (try englishIpaToRespelling(gpa, "/ˈtʃɑː.kə.lət/")).?;
    defer gpa.free(r4);
    try std.testing.expectEqualStrings("CHAH-kuh-luht", r4);
}

test "extractFromHtml extracts IPA, respelling, and audio resources from DSL/StarDict/MDict HTML" {
    const gpa = std.testing.allocator;

    const html =
        \\<div class="dsl-entry">
        \\  <span class="dsl-t">[ˌsɛr.ənˈdɪp.ɪ.ti]</span>
        \\  <a class="dsl-sound" href="thedict-res://en-uk/audio/serendipity.mp3">🔊</a>
        \\  <audio src="thedict-res://en-uk/audio/serendipity_us.wav"></audio>
        \\  <a href="entry://luck">luck</a>
        \\</div>
    ;

    var info = try extractFromHtml(gpa, html, "English");
    defer info.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 1), info.items.len);
    try std.testing.expectEqualStrings("[ˌsɛr.ənˈdɪp.ɪ.ti]", info.items[0].ipa);
    try std.testing.expectEqualStrings("sehr-uhn-DIP-ih-tee", info.items[0].respelling.?);
    try std.testing.expectEqual(@as(usize, 2), info.audio_urls.len);
    try std.testing.expectEqualStrings("thedict-res://en-uk/audio/serendipity.mp3", info.audio_urls[0]);
    try std.testing.expectEqualStrings("thedict-res://en-uk/audio/serendipity_us.wav", info.audio_urls[1]);
}

test "extractFromHtml skips English respelling for non-English dictionaries" {
    const gpa = std.testing.allocator;

    const html = "<div class=\"sd-phonetic\">/ˈkʲit/</div>";
    var info = try extractFromHtml(gpa, html, "Ukrainian");
    defer info.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 1), info.items.len);
    try std.testing.expectEqualStrings("/ˈkʲit/", info.items[0].ipa);
    try std.testing.expect(info.items[0].respelling == null);
}
