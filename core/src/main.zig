const std = @import("std");
const td = @import("thedict");
const Io = std.Io;

const usage =
    \\thedict — offline multi-dictionary CLI
    \\
    \\Usage:
    \\  thedict [--data <dir>] <command> [args...]
    \\
    \\Commands:
    \\  import-mdict    <file.mdx> [--mdd <file.mdd>] [--css <file.css>]
    \\  import-slob     <file.slob>
    \\  import-stardict <file.ifo>
    \\  import-dsl      <file.dsl|file.dsl.dz>
    \\  attach          <file.thedict>
    \\  import-lemmas   <file.tsv> [--lang <code>] [--title <name>]
    \\  attach-lemmas   <file.lemma>
    \\  list-lemmas
    \\  list
    \\  search          <query> [--dict <id>] [--limit <n>]
    \\  search-body     <query> [--dict <id>] [--limit <n>]
    \\  index-body      [--dict <id>]
    \\  lookup          <word> [--dict <id>] [--theme light|dark|sepia] [--scale <f>] [--html-out <file.html>]
    \\  history         [--clear]
    \\  bookmarks
    \\
;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var stdout_buf: [4096]u8 = undefined;
    var stdout_fw: Io.File.Writer = .init(.stdout(), init.io, &stdout_buf);
    const out = &stdout_fw.interface;
    defer out.flush() catch {};

    var data_dir: []const u8 = "./data";
    var idx: usize = 1;
    if (idx + 1 < args.len and std.mem.eql(u8, args[idx], "--data")) {
        data_dir = args[idx + 1];
        idx += 2;
    }

    if (idx >= args.len) {
        try out.writeAll(usage);
        return;
    }

    const cmd = args[idx];
    idx += 1;

    if (std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "help")) {
        try out.writeAll(usage);
        return;
    }

    const lib = try td.Library.open(gpa, data_dir);
    defer lib.close();

    if (std.mem.eql(u8, cmd, "import-mdict")) {
        if (idx >= args.len) return error.MissingArgument;
        const mdx_path = args[idx];
        idx += 1;
        var mdd_path: ?[]const u8 = null;
        var css_path: ?[]const u8 = null;
        while (idx + 1 < args.len) : (idx += 2) {
            if (std.mem.eql(u8, args[idx], "--mdd")) {
                mdd_path = args[idx + 1];
            } else if (std.mem.eql(u8, args[idx], "--css")) {
                css_path = args[idx + 1];
            }
        }
        const json = try lib.importMdictJson(mdx_path, mdd_path, css_path);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "import-slob")) {
        if (idx >= args.len) return error.MissingArgument;
        const json = try lib.importSlobJson(args[idx]);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "import-stardict")) {
        if (idx >= args.len) return error.MissingArgument;
        const json = try lib.importStardictJson(args[idx]);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "import-dsl")) {
        if (idx >= args.len) return error.MissingArgument;
        const json = try lib.importDslJson(args[idx]);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "attach")) {
        if (idx >= args.len) return error.MissingArgument;
        const json = try lib.attachDictJson(args[idx]);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "import-lemmas")) {
        if (idx >= args.len) return error.MissingArgument;
        const tsv_path = args[idx];
        idx += 1;
        var lang: []const u8 = "";
        var title: []const u8 = "";
        while (idx + 1 < args.len) : (idx += 2) {
            if (std.mem.eql(u8, args[idx], "--lang")) {
                lang = args[idx + 1];
            } else if (std.mem.eql(u8, args[idx], "--title")) {
                title = args[idx + 1];
            }
        }
        const json = try lib.importLemmasTsvJson(tsv_path, lang, title);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "attach-lemmas")) {
        if (idx >= args.len) return error.MissingArgument;
        const json = try lib.attachLemmaPackJson(args[idx]);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "list-lemmas")) {
        const json = try lib.listLemmaPacksJson();
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "list")) {
        const json = try lib.listDictionariesJson();
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "search")) {
        if (idx >= args.len) return error.MissingArgument;
        const query = args[idx];
        idx += 1;
        var dict_filter: ?[]const u8 = null;
        var limit: u32 = 20;
        while (idx + 1 < args.len) : (idx += 2) {
            if (std.mem.eql(u8, args[idx], "--dict")) {
                dict_filter = args[idx + 1];
            } else if (std.mem.eql(u8, args[idx], "--limit")) {
                limit = std.fmt.parseInt(u32, args[idx + 1], 10) catch 20;
            }
        }
        const json = try lib.searchJson(query, dict_filter, limit);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "search-body")) {
        if (idx >= args.len) return error.MissingArgument;
        const query = args[idx];
        idx += 1;
        var dict_filter: ?[]const u8 = null;
        var limit: u32 = 20;
        while (idx + 1 < args.len) : (idx += 2) {
            if (std.mem.eql(u8, args[idx], "--dict")) {
                dict_filter = args[idx + 1];
            } else if (std.mem.eql(u8, args[idx], "--limit")) {
                limit = std.fmt.parseInt(u32, args[idx + 1], 10) catch 20;
            }
        }
        try lib.buildFullTextIndex(dict_filter, null, null);
        const json = try lib.searchFullTextJson(query, dict_filter, limit);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else if (std.mem.eql(u8, cmd, "index-body")) {
        var dict_filter: ?[]const u8 = null;
        while (idx + 1 < args.len) : (idx += 2) {
            if (std.mem.eql(u8, args[idx], "--dict")) {
                dict_filter = args[idx + 1];
            }
        }
        try lib.buildFullTextIndex(dict_filter, null, null);
        try out.writeAll("{\"ok\":true}\n");
    } else if (std.mem.eql(u8, cmd, "lookup")) {
        if (idx >= args.len) return error.MissingArgument;
        const word = args[idx];
        idx += 1;
        var dict_filter: ?[]const u8 = null;
        var theme: td.Theme = .light;
        var scale: f32 = 1.0;
        var html_out: ?[]const u8 = null;

        while (idx + 1 < args.len) : (idx += 2) {
            if (std.mem.eql(u8, args[idx], "--dict")) {
                dict_filter = args[idx + 1];
            } else if (std.mem.eql(u8, args[idx], "--theme")) {
                const t = args[idx + 1];
                if (std.mem.eql(u8, t, "dark")) theme = .dark else if (std.mem.eql(u8, t, "sepia")) theme = .sepia else theme = .light;
            } else if (std.mem.eql(u8, args[idx], "--scale")) {
                scale = std.fmt.parseFloat(f32, args[idx + 1]) catch 1.0;
            } else if (std.mem.eql(u8, args[idx], "--html-out")) {
                html_out = args[idx + 1];
            }
        }

        const json = try lib.lookupHtmlJson(word, dict_filter, theme, scale);
        defer gpa.free(json);

        if (html_out) |out_path| {
            // Parse the rendered "html" string out of JSON and write it to `out_path`
            const parsed = try std.json.parseFromSlice(
                struct { html: []const u8, found: bool },
                gpa,
                json,
                .{ .ignore_unknown_fields = true },
            );
            defer parsed.deinit();

            const file = try Io.Dir.cwd().createFile(init.io, out_path, .{});
            defer file.close(init.io);
            var wbuf: [4096]u8 = undefined;
            var fw = file.writer(init.io, &wbuf);
            try fw.interface.writeAll(parsed.value.html);
            try fw.interface.flush();

            try out.print("Wrote rendered HTML ({d} bytes, found={}) to {s}\n", .{
                parsed.value.html.len,
                parsed.value.found,
                out_path,
            });
        } else {
            try out.print("{s}\n", .{json});
        }
    } else if (std.mem.eql(u8, cmd, "history")) {
        if (idx < args.len and std.mem.eql(u8, args[idx], "--clear")) {
            try lib.clearHistory();
            try out.writeAll("[]\n");
        } else {
            const json = try lib.listHistoryJson(50);
            defer gpa.free(json);
            try out.print("{s}\n", .{json});
        }
    } else if (std.mem.eql(u8, cmd, "bookmarks")) {
        const json = try lib.listBookmarksJson(100);
        defer gpa.free(json);
        try out.print("{s}\n", .{json});
    } else {
        try out.print("Unknown command: {s}\n\n{s}", .{ cmd, usage });
    }
}
