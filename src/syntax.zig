const std = @import("std");
const render_commands = @import("render_commands.zig");

/// Supported languages for line-oriented syntax highlighting.
pub const Language = enum {
    plain,
    zig,
    rust,
    python,
    json,
    markdown,
    shell,

    /// Detect language from a file path or filename based on its extension.
    pub fn fromExtension(path: []const u8) Language {
        if (path.len == 0) return .plain;

        // Isolate basename after the last '/' or '\'.
        var base_start: usize = 0;
        for (path, 0..) |c, i| {
            if (c == '/' or c == '\\') {
                base_start = i + 1;
            }
        }
        const basename = path[base_start..];
        if (basename.len == 0) return .plain;

        // Handle common extensionless shell dotfiles/filenames.
        if (eqlAsciiIgnoreCase(basename, ".bashrc") or
            eqlAsciiIgnoreCase(basename, ".bash_profile") or
            eqlAsciiIgnoreCase(basename, ".zshrc") or
            eqlAsciiIgnoreCase(basename, ".zprofile") or
            eqlAsciiIgnoreCase(basename, ".profile") or
            eqlAsciiIgnoreCase(basename, "bashrc") or
            eqlAsciiIgnoreCase(basename, "zshrc"))
        {
            return .shell;
        }

        // Find the last '.' in basename (ignoring a leading dot with no other dot).
        var dot_pos: ?usize = null;
        var i: usize = basename.len;
        while (i > 0) {
            i -= 1;
            if (basename[i] == '.') {
                if (i > 0) {
                    dot_pos = i;
                }
                break;
            }
        }

        const ext = if (dot_pos) |pos| basename[pos + 1 ..] else return .plain;
        if (ext.len == 0) return .plain;

        if (eqlAsciiIgnoreCase(ext, "zig") or eqlAsciiIgnoreCase(ext, "zon")) return .zig;
        if (eqlAsciiIgnoreCase(ext, "rs")) return .rust;
        if (eqlAsciiIgnoreCase(ext, "py") or eqlAsciiIgnoreCase(ext, "pyi") or eqlAsciiIgnoreCase(ext, "pyw")) return .python;
        if (eqlAsciiIgnoreCase(ext, "json") or eqlAsciiIgnoreCase(ext, "jsonc")) return .json;
        if (eqlAsciiIgnoreCase(ext, "md") or eqlAsciiIgnoreCase(ext, "markdown") or eqlAsciiIgnoreCase(ext, "mdx")) return .markdown;
        if (eqlAsciiIgnoreCase(ext, "sh") or
            eqlAsciiIgnoreCase(ext, "bash") or
            eqlAsciiIgnoreCase(ext, "zsh") or
            eqlAsciiIgnoreCase(ext, "ksh") or
            eqlAsciiIgnoreCase(ext, "fish"))
        {
            return .shell;
        }

        return .plain;
    }

    /// Human-readable display name for the language.
    pub fn name(self: Language) []const u8 {
        return switch (self) {
            .plain => "Plain",
            .zig => "Zig",
            .rust => "Rust",
            .python => "Python",
            .json => "JSON",
            .markdown => "Markdown",
            .shell => "Shell",
        };
    }
};

/// Semantic token categories produced by `tokenizeLine`.
pub const TokenKind = enum {
    plain,
    keyword,
    type_name,
    string,
    number,
    comment,
    builtin,
    operator,
    punctuation,
    heading,
};

/// Byte-range token span `[start, end)` within a tokenized line.
pub const Token = struct {
    start: usize,
    end: usize,
    kind: TokenKind,
};

/// 24-bit RGB color palette for syntax highlighting.
pub const SyntaxTheme = struct {
    plain: u32,
    keyword: u32,
    type_name: u32,
    string: u32,
    number: u32,
    comment: u32,
    builtin: u32,
    operator: u32,
    punctuation: u32,
    heading: u32,

    /// Crisp high-contrast neon/phosphor-friendly dark theme.
    pub const default: SyntaxTheme = .{
        .plain = 0xE6EDF3,
        .keyword = 0xFF5FA2,
        .type_name = 0x38E8FF,
        .string = 0x7CFC6E,
        .number = 0xFFB84D,
        .comment = 0x6E7F91,
        .builtin = 0xC78CFF,
        .operator = 0xFF7B72,
        .punctuation = 0x9BAAC0,
        .heading = 0xFFE066,
    };

    /// Derive a cohesive syntax theme from application accent, secondary, text, and muted RGB colors.
    pub fn fromAccent(accent_rgb: u32, secondary_rgb: u32, text_rgb: u32, muted_rgb: u32) SyntaxTheme {
        const accent = accent_rgb & 0x00FFFFFF;
        const secondary = secondary_rgb & 0x00FFFFFF;
        const text = text_rgb & 0x00FFFFFF;
        const muted = muted_rgb & 0x00FFFFFF;

        return .{
            .plain = text,
            .keyword = accent,
            .type_name = secondary,
            .string = blendRgb(secondary, 0x7CFC6E, 140),
            .number = blendRgb(accent, 0xFFB84D, 140),
            .comment = muted,
            .builtin = blendRgb(accent, secondary, 128),
            .operator = blendRgb(accent, text, 96),
            .punctuation = blendRgb(muted, text, 96),
            .heading = blendRgb(accent, 0xFFE066, 96),
        };
    }

    /// Map a `TokenKind` to a `render_commands.Style` (bold keywords/headings, italic comments).
    pub fn styleFor(self: SyntaxTheme, kind: TokenKind) render_commands.Style {
        const rgb: u32 = switch (kind) {
            .plain => self.plain,
            .keyword => self.keyword,
            .type_name => self.type_name,
            .string => self.string,
            .number => self.number,
            .comment => self.comment,
            .builtin => self.builtin,
            .operator => self.operator,
            .punctuation => self.punctuation,
            .heading => self.heading,
        };
        return .{
            .fg = .{ .rgb = rgb & 0x00FFFFFF },
            .bold = (kind == .keyword or kind == .heading),
            .italic = (kind == .comment),
        };
    }
};

/// Tokenize a single line of source code into `out_buf` with zero heap allocations.
///
/// Emits non-overlapping, sorted `Token` spans covering `line` (coalescing adjacent spans
/// of the same kind). If `out_buf` fills up, tokenization stops gracefully without panicking.
/// Multi-byte UTF-8 sequences are never split mid-character.
pub fn tokenizeLine(lang: Language, line: []const u8, out_buf: []Token) []Token {
    if (line.len == 0 or out_buf.len == 0) return out_buf[0..0];

    var emitter: Emitter = .{ .buf = out_buf };
    switch (lang) {
        .plain => emitter.push(0, line.len, .plain),
        .zig => tokenizeZig(line, &emitter),
        .rust => tokenizeRust(line, &emitter),
        .python => tokenizePython(line, &emitter),
        .json => tokenizeJson(line, &emitter),
        .markdown => tokenizeMarkdown(line, &emitter),
        .shell => tokenizeShell(line, &emitter),
    }
    return emitter.slice();
}

// ---------------------------------------------------------------------------
// Internal Emitter & Helpers
// ---------------------------------------------------------------------------

const Emitter = struct {
    buf: []Token,
    len: usize = 0,

    fn push(self: *Emitter, start: usize, end: usize, kind: TokenKind) void {
        if (start >= end) return;
        if (self.len > 0) {
            const prev = &self.buf[self.len - 1];
            if (prev.kind == kind and prev.end == start) {
                prev.end = end;
                return;
            }
        }
        if (self.len >= self.buf.len) return;
        self.buf[self.len] = .{ .start = start, .end = end, .kind = kind };
        self.len += 1;
    }

    fn slice(self: Emitter) []Token {
        return self.buf[0..self.len];
    }
};

fn blendRgb(a: u32, b: u32, t: u8) u32 {
    const ar: u32 = (a >> 16) & 0xFF;
    const ag: u32 = (a >> 8) & 0xFF;
    const ab: u32 = a & 0xFF;

    const br: u32 = (b >> 16) & 0xFF;
    const bg: u32 = (b >> 8) & 0xFF;
    const bb: u32 = b & 0xFF;

    const wt: u32 = t;
    const inv: u32 = 255 - wt;

    const r: u32 = (ar * inv + br * wt + 127) / 255;
    const g: u32 = (ag * inv + bg * wt + 127) / 255;
    const bl: u32 = (ab * inv + bb * wt + 127) / 255;

    return (r << 16) | (g << 8) | bl;
}

fn eqlAsciiIgnoreCase(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        if (toLowerAscii(ca) != toLowerAscii(cb)) return false;
    }
    return true;
}

fn toLowerAscii(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

/// Returns the byte length of the UTF-8 sequence starting at `line[pos]`.
/// Valid multi-byte sequences return 2..4; ASCII or invalid/truncated bytes return 1.
fn utf8SeqLen(line: []const u8, pos: usize) usize {
    if (pos >= line.len) return 0;
    const b = line[pos];
    if (b < 0x80) return 1;
    const expected: usize = if ((b & 0xE0) == 0xC0)
        2
    else if ((b & 0xF0) == 0xE0)
        3
    else if ((b & 0xF8) == 0xF0)
        4
    else
        1;
    if (pos + expected > line.len) return 1;
    var k: usize = 1;
    while (k < expected) : (k += 1) {
        if ((line[pos + k] & 0xC0) != 0x80) return 1;
    }
    return expected;
}

fn isIdentStart(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_';
}

fn isIdentContinue(c: u8) bool {
    return isIdentStart(c) or (c >= '0' and c <= '9');
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isHexDigit(c: u8) bool {
    return isDigit(c) or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F');
}

fn isOctDigit(c: u8) bool {
    return c >= '0' and c <= '7';
}

fn isBinDigit(c: u8) bool {
    return c == '0' or c == '1';
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r';
}

fn isOperatorChar(c: u8) bool {
    return switch (c) {
        '+', '-', '*', '/', '%', '=', '!', '<', '>', '&', '|', '^', '~', '?' => true,
        else => false,
    };
}

fn isPunctChar(c: u8) bool {
    return switch (c) {
        '(', ')', '[', ']', '{', '}', ':', ';', ',', '.' => true,
        else => false,
    };
}

fn inList(word: []const u8, comptime list: []const []const u8) bool {
    inline for (list) |item| {
        if (std.mem.eql(u8, word, item)) return true;
    }
    return false;
}

/// Scan a quoted string starting at `start` (`line[start] == quote`), honoring `\` escapes.
/// Returns the index immediately after the closing quote, or `line.len` if unclosed.
fn scanQuotedString(line: []const u8, start: usize, quote: u8, allow_escapes: bool) usize {
    var i = start + 1;
    while (i < line.len) {
        const c = line[i];
        if (allow_escapes and c == '\\') {
            i += 1;
            if (i < line.len) {
                i += utf8SeqLen(line, i);
            }
            continue;
        }
        if (c == quote) {
            return i + 1;
        }
        i += utf8SeqLen(line, i);
    }
    return line.len;
}

/// Scan an inline `/* ... */` block comment starting at `start`.
/// Returns index after `*/`, or `line.len` if unclosed on this line.
fn scanBlockComment(line: []const u8, start: usize) usize {
    var i = start + 2;
    while (i + 1 < line.len) {
        if (line[i] == '*' and line[i + 1] == '/') {
            return i + 2;
        }
        i += utf8SeqLen(line, i);
    }
    return line.len;
}

/// Scan a numeric literal (decimal, `0x` hex, `0b` binary, `0o` octal, float, underscores).
fn scanNumber(line: []const u8, start: usize, allow_rust_suffix: bool) usize {
    var i = start;
    if (i + 1 < line.len and line[i] == '0') {
        const next = line[i + 1];
        if (next == 'x' or next == 'X') {
            i += 2;
            while (i < line.len and (isHexDigit(line[i]) or line[i] == '_')) : (i += 1) {}
            if (i < line.len and (line[i] == 'p' or line[i] == 'P')) {
                i += 1;
                if (i < line.len and (line[i] == '+' or line[i] == '-')) i += 1;
                while (i < line.len and (isDigit(line[i]) or line[i] == '_')) : (i += 1) {}
            }
            return scanOptionalNumSuffix(line, i, allow_rust_suffix);
        } else if (next == 'b' or next == 'B') {
            i += 2;
            while (i < line.len and (isBinDigit(line[i]) or line[i] == '_')) : (i += 1) {}
            return scanOptionalNumSuffix(line, i, allow_rust_suffix);
        } else if (next == 'o' or next == 'O') {
            i += 2;
            while (i < line.len and (isOctDigit(line[i]) or line[i] == '_')) : (i += 1) {}
            return scanOptionalNumSuffix(line, i, allow_rust_suffix);
        }
    }

    while (i < line.len and (isDigit(line[i]) or line[i] == '_')) : (i += 1) {}

    // Fractional part: `.` followed by a digit (avoids consuming `..` range operator or method calls).
    if (i + 1 < line.len and line[i] == '.' and isDigit(line[i + 1])) {
        i += 1;
        while (i < line.len and (isDigit(line[i]) or line[i] == '_')) : (i += 1) {}
    }

    // Scientific exponent: `e`/`E` followed by optional `+/-` and at least one digit.
    if (i < line.len and (line[i] == 'e' or line[i] == 'E')) {
        var j = i + 1;
        if (j < line.len and (line[j] == '+' or line[j] == '-')) j += 1;
        if (j < line.len and isDigit(line[j])) {
            i = j;
            while (i < line.len and (isDigit(line[i]) or line[i] == '_')) : (i += 1) {}
        }
    }

    return scanOptionalNumSuffix(line, i, allow_rust_suffix);
}

fn scanOptionalNumSuffix(line: []const u8, pos: usize, allow_rust_suffix: bool) usize {
    if (!allow_rust_suffix or pos >= line.len) return pos;
    if (line[pos] == 'u' or line[pos] == 'i' or line[pos] == 'f') {
        var j = pos;
        while (j < line.len and isIdentContinue(line[j])) : (j += 1) {}
        const suffix = line[pos..j];
        if (inList(suffix, &.{
            "u8",   "u16", "u32", "u64", "u128", "usize",
            "i8",   "i16", "i32", "i64", "i128", "isize",
            "f32",  "f64",
        })) {
            return j;
        }
    }
    return pos;
}

// ---------------------------------------------------------------------------
// Zig Tokenizer
// ---------------------------------------------------------------------------

const zig_keywords = [_][]const u8{
    "addrspace", "align",     "allowzero", "and",       "anyframe",  "anytype",
    "asm",       "async",     "await",     "break",     "callconv",  "catch",
    "comptime",  "const",     "continue",  "defer",     "else",      "enum",
    "errdefer",  "error",     "export",    "extern",    "false",     "fn",
    "for",       "if",        "inline",    "linksection", "noalias", "noinline",
    "nosuspend", "null",      "opaque",    "or",        "orelse",    "packed",
    "pub",       "resume",    "return",    "struct",    "suspend",   "switch",
    "test",      "threadlocal", "true",    "try",       "undefined", "union",
    "unreachable", "usingnamespace", "var", "volatile", "while",
};

const zig_types = [_][]const u8{
    "bool",        "void",         "noreturn",      "type",
    "anyerror",    "anyopaque",    "comptime_int",  "comptime_float",
    "isize",       "usize",        "f16",           "f32",
    "f64",         "f80",          "f128",          "c_char",
    "c_short",     "c_ushort",     "c_int",         "c_uint",
    "c_long",      "c_ulong",      "c_longlong",    "c_ulonglong",
    "c_longdouble",
};

fn isZigIntType(word: []const u8) bool {
    if (word.len < 2) return false;
    if (word[0] != 'u' and word[0] != 'i') return false;
    if (word[1] == '0') return word.len == 2;
    for (word[1..]) |c| {
        if (!isDigit(c)) return false;
    }
    return true;
}

fn tokenizeZig(line: []const u8, emitter: *Emitter) void {
    var i: usize = 0;
    while (i < line.len) {
        const c = line[i];

        // Line comment: //
        if (c == '/' and i + 1 < line.len and line[i + 1] == '/') {
            emitter.push(i, line.len, .comment);
            return;
        }

        // Inline block comment: /* ... */
        if (c == '/' and i + 1 < line.len and line[i + 1] == '*') {
            const end = scanBlockComment(line, i);
            emitter.push(i, end, .comment);
            i = end;
            continue;
        }

        // Zig multiline string literal: \\...
        if (c == '\\' and i + 1 < line.len and line[i + 1] == '\\') {
            emitter.push(i, line.len, .string);
            return;
        }

        // Double-quoted string or single-quoted char literal
        if (c == '"' or c == '\'') {
            const end = scanQuotedString(line, i, c, true);
            emitter.push(i, end, .string);
            i = end;
            continue;
        }

        // Zig builtin: @ident
        if (c == '@' and i + 1 < line.len and isIdentStart(line[i + 1])) {
            var end = i + 2;
            while (end < line.len and isIdentContinue(line[end])) : (end += 1) {}
            emitter.push(i, end, .builtin);
            i = end;
            continue;
        }

        // Numeric literal
        if (isDigit(c)) {
            const end = scanNumber(line, i, false);
            emitter.push(i, end, .number);
            i = end;
            continue;
        }

        // Identifier / keyword / type
        if (isIdentStart(c)) {
            var end = i + 1;
            while (end < line.len and isIdentContinue(line[end])) : (end += 1) {}
            const word = line[i..end];
            const kind: TokenKind = if (inList(word, &zig_keywords))
                .keyword
            else if (inList(word, &zig_types) or isZigIntType(word))
                .type_name
            else
                .plain;
            emitter.push(i, end, kind);
            i = end;
            continue;
        }

        if (isOperatorChar(c)) {
            emitter.push(i, i + 1, .operator);
            i += 1;
            continue;
        }

        if (isPunctChar(c)) {
            emitter.push(i, i + 1, .punctuation);
            i += 1;
            continue;
        }

        const step = utf8SeqLen(line, i);
        emitter.push(i, i + step, .plain);
        i += step;
    }
}

// ---------------------------------------------------------------------------
// Rust Tokenizer
// ---------------------------------------------------------------------------

const rust_keywords = [_][]const u8{
    "as",     "async",  "await",  "break",  "const",  "continue",
    "crate",  "dyn",    "else",   "enum",   "extern", "false",
    "fn",     "for",    "if",     "impl",   "in",     "let",
    "loop",   "match",  "mod",    "move",   "mut",    "pub",
    "ref",    "return", "self",   "static", "struct", "super",
    "trait",  "true",   "type",   "unsafe", "use",    "where",
    "while",  "yield",
};

const rust_types = [_][]const u8{
    "bool",     "char",     "str",      "Self",
    "i8",       "i16",      "i32",      "i64",      "i128",     "isize",
    "u8",       "u16",      "u32",      "u64",      "u128",     "usize",
    "f32",      "f64",
    "String",   "Vec",      "Option",   "Result",   "Box",      "Rc",
    "Arc",      "HashMap",  "HashSet",  "BTreeMap", "BTreeSet", "Cow",
    "Pin",      "Cell",     "RefCell",  "Mutex",    "RwLock",
};

const rust_builtins = [_][]const u8{
    "Some", "None", "Ok", "Err",
};

fn scanRustRawString(line: []const u8, start: usize) ?usize {
    if (line[start] != 'r') return null;
    var i = start + 1;
    var hashes: usize = 0;
    while (i < line.len and line[i] == '#') : (i += 1) {
        hashes += 1;
    }
    if (i >= line.len or line[i] != '"') return null;
    i += 1;
    while (i < line.len) {
        if (line[i] == '"') {
            var h: usize = 0;
            while (h < hashes and i + 1 + h < line.len and line[i + 1 + h] == '#') : (h += 1) {}
            if (h == hashes) {
                return i + 1 + hashes;
            }
        }
        i += utf8SeqLen(line, i);
    }
    return line.len;
}

/// Try scanning a Rust char literal `'x'` or `'\n'` or `'\u{...}'`.
/// Returns null if it looks like a lifetime (`'a`, `'static`).
fn scanRustCharLiteral(line: []const u8, start: usize) ?usize {
    if (start + 1 >= line.len) return null;
    if (line[start + 1] == '\\') {
        var i = start + 2;
        if (i < line.len) i += utf8SeqLen(line, i);
        while (i < line.len and line[i] != '\'') {
            i += utf8SeqLen(line, i);
        }
        return if (i < line.len) i + 1 else line.len;
    }
    const ch_len = utf8SeqLen(line, start + 1);
    const close_pos = start + 1 + ch_len;
    if (close_pos < line.len and line[close_pos] == '\'') {
        return close_pos + 1;
    }
    return null;
}

fn tokenizeRust(line: []const u8, emitter: *Emitter) void {
    var i: usize = 0;
    while (i < line.len) {
        const c = line[i];

        // Line comment: //
        if (c == '/' and i + 1 < line.len and line[i + 1] == '/') {
            emitter.push(i, line.len, .comment);
            return;
        }

        // Inline block comment: /* ... */
        if (c == '/' and i + 1 < line.len and line[i + 1] == '*') {
            const end = scanBlockComment(line, i);
            emitter.push(i, end, .comment);
            i = end;
            continue;
        }

        // Raw string literal: r"..." or r#"..."#
        if (c == 'r') {
            if (scanRustRawString(line, i)) |end| {
                emitter.push(i, end, .string);
                i = end;
                continue;
            }
        }

        // Double-quoted string
        if (c == '"') {
            const end = scanQuotedString(line, i, '"', true);
            emitter.push(i, end, .string);
            i = end;
            continue;
        }

        // Char literal vs lifetime
        if (c == '\'') {
            if (scanRustCharLiteral(line, i)) |end| {
                emitter.push(i, end, .string);
                i = end;
                continue;
            }
            if (i + 1 < line.len and isIdentStart(line[i + 1])) {
                var end = i + 2;
                while (end < line.len and isIdentContinue(line[end])) : (end += 1) {}
                emitter.push(i, end, .type_name);
                i = end;
                continue;
            }
            emitter.push(i, i + 1, .punctuation);
            i += 1;
            continue;
        }

        // Numeric literal
        if (isDigit(c)) {
            const end = scanNumber(line, i, true);
            emitter.push(i, end, .number);
            i = end;
            continue;
        }

        // Identifier / macro! / keyword / type / builtin
        if (isIdentStart(c)) {
            var end = i + 1;
            while (end < line.len and isIdentContinue(line[end])) : (end += 1) {}
            if (end < line.len and line[end] == '!') {
                // Rust macro invocation (e.g. println!, vec!, format!)
                emitter.push(i, end + 1, .builtin);
                i = end + 1;
                continue;
            }
            const word = line[i..end];
            const kind: TokenKind = if (inList(word, &rust_keywords))
                .keyword
            else if (inList(word, &rust_types))
                .type_name
            else if (inList(word, &rust_builtins))
                .builtin
            else
                .plain;
            emitter.push(i, end, kind);
            i = end;
            continue;
        }

        if (isOperatorChar(c)) {
            emitter.push(i, i + 1, .operator);
            i += 1;
            continue;
        }

        if (isPunctChar(c) or c == '#') {
            emitter.push(i, i + 1, .punctuation);
            i += 1;
            continue;
        }

        const step = utf8SeqLen(line, i);
        emitter.push(i, i + step, .plain);
        i += step;
    }
}

// ---------------------------------------------------------------------------
// Python Tokenizer
// ---------------------------------------------------------------------------

const python_keywords = [_][]const u8{
    "False",    "None",     "True",     "and",      "as",       "assert",
    "async",    "await",    "break",    "class",    "continue", "def",
    "del",      "elif",     "else",     "except",   "finally",  "for",
    "from",     "global",   "if",       "import",   "in",       "is",
    "lambda",   "nonlocal", "not",      "or",       "pass",     "raise",
    "return",   "try",      "while",    "with",     "yield",
};

const python_types = [_][]const u8{
    "int",      "float",    "str",      "bool",     "bytes",    "bytearray",
    "list",     "dict",     "set",      "frozenset", "tuple",   "object",
    "type",     "complex",  "memoryview", "Any",    "Optional", "Union",
    "List",     "Dict",     "Set",      "Tuple",    "Callable", "Sequence",
    "Mapping",
};

const python_builtins = [_][]const u8{
    "print",      "len",        "range",      "enumerate",  "zip",
    "map",        "filter",     "sorted",     "reversed",   "sum",
    "min",        "max",        "abs",        "all",        "any",
    "isinstance", "issubclass", "hasattr",    "getattr",    "setattr",
    "super",      "open",       "id",         "repr",       "hash",
    "iter",       "next",       "input",      "format",     "chr",
    "ord",        "hex",        "bin",        "oct",        "round",
    "pow",        "divmod",     "self",       "cls",
};

fn isPythonStringPrefixChar(c: u8) bool {
    return switch (c) {
        'r', 'R', 'b', 'B', 'f', 'F', 'u', 'U' => true,
        else => false,
    };
}

fn scanPythonTripleString(line: []const u8, start: usize, quote: u8) usize {
    var i = start + 3;
    while (i < line.len) {
        if (line[i] == '\\') {
            i += 1;
            if (i < line.len) i += utf8SeqLen(line, i);
            continue;
        }
        if (i + 2 < line.len and line[i] == quote and line[i + 1] == quote and line[i + 2] == quote) {
            return i + 3;
        }
        i += utf8SeqLen(line, i);
    }
    return line.len;
}

fn tokenizePython(line: []const u8, emitter: *Emitter) void {
    var i: usize = 0;
    while (i < line.len) {
        const c = line[i];

        // Line comment: #
        if (c == '#') {
            emitter.push(i, line.len, .comment);
            return;
        }

        // Decorator: @decorator or @pkg.decorator
        if (c == '@' and i + 1 < line.len and isIdentStart(line[i + 1])) {
            var end = i + 2;
            while (end < line.len and (isIdentContinue(line[end]) or line[end] == '.')) : (end += 1) {}
            emitter.push(i, end, .builtin);
            i = end;
            continue;
        }

        // Prefixed string literal: f"...", r'...', rb"...", etc.
        if (isPythonStringPrefixChar(c)) {
            var q_pos: ?usize = null;
            if (i + 1 < line.len and (line[i + 1] == '"' or line[i + 1] == '\'')) {
                q_pos = i + 1;
            } else if (i + 2 < line.len and isPythonStringPrefixChar(line[i + 1]) and (line[i + 2] == '"' or line[i + 2] == '\'')) {
                q_pos = i + 2;
            }
            if (q_pos) |qp| {
                const q = line[qp];
                const end = if (qp + 2 < line.len and line[qp + 1] == q and line[qp + 2] == q)
                    scanPythonTripleString(line, qp, q)
                else
                    scanQuotedString(line, qp, q, true);
                emitter.push(i, end, .string);
                i = end;
                continue;
            }
        }

        // Triple-quoted or single/double-quoted string
        if (c == '"' or c == '\'') {
            const end = if (i + 2 < line.len and line[i + 1] == c and line[i + 2] == c)
                scanPythonTripleString(line, i, c)
            else
                scanQuotedString(line, i, c, true);
            emitter.push(i, end, .string);
            i = end;
            continue;
        }

        // Numeric literal
        if (isDigit(c)) {
            var end = scanNumber(line, i, false);
            if (end < line.len and (line[end] == 'j' or line[end] == 'J')) {
                end += 1;
            }
            emitter.push(i, end, .number);
            i = end;
            continue;
        }

        // Identifier / keyword / type / builtin
        if (isIdentStart(c)) {
            var end = i + 1;
            while (end < line.len and isIdentContinue(line[end])) : (end += 1) {}
            const word = line[i..end];
            const kind: TokenKind = if (inList(word, &python_keywords))
                .keyword
            else if (inList(word, &python_types))
                .type_name
            else if (inList(word, &python_builtins))
                .builtin
            else
                .plain;
            emitter.push(i, end, kind);
            i = end;
            continue;
        }

        if (isOperatorChar(c) or c == '@') {
            emitter.push(i, i + 1, .operator);
            i += 1;
            continue;
        }

        if (isPunctChar(c)) {
            emitter.push(i, i + 1, .punctuation);
            i += 1;
            continue;
        }

        const step = utf8SeqLen(line, i);
        emitter.push(i, i + step, .plain);
        i += step;
    }
}

// ---------------------------------------------------------------------------
// JSON Tokenizer
// ---------------------------------------------------------------------------

fn tokenizeJson(line: []const u8, emitter: *Emitter) void {
    var i: usize = 0;
    while (i < line.len) {
        const c = line[i];

        // String literal: distinguish object keys (followed by optional whitespace + ':') from string values.
        if (c == '"') {
            const end = scanQuotedString(line, i, '"', true);
            var look = end;
            while (look < line.len and isSpace(line[look])) : (look += 1) {}
            const is_key = (look < line.len and line[look] == ':');
            emitter.push(i, end, if (is_key) .type_name else .string);
            i = end;
            continue;
        }

        // JSON number (including leading '-')
        if (isDigit(c) or (c == '-' and i + 1 < line.len and isDigit(line[i + 1]))) {
            const start = i;
            if (c == '-') i += 1;
            const end = scanNumber(line, i, false);
            emitter.push(start, end, .number);
            i = end;
            continue;
        }

        // Booleans and null
        if (isIdentStart(c)) {
            var end = i + 1;
            while (end < line.len and isIdentContinue(line[end])) : (end += 1) {}
            const word = line[i..end];
            const kind: TokenKind = if (std.mem.eql(u8, word, "true") or
                std.mem.eql(u8, word, "false") or
                std.mem.eql(u8, word, "null"))
                .keyword
            else
                .plain;
            emitter.push(i, end, kind);
            i = end;
            continue;
        }

        if (c == '{' or c == '}' or c == '[' or c == ']' or c == ':' or c == ',') {
            emitter.push(i, i + 1, .punctuation);
            i += 1;
            continue;
        }

        const step = utf8SeqLen(line, i);
        emitter.push(i, i + step, .plain);
        i += step;
    }
}

// ---------------------------------------------------------------------------
// Markdown Tokenizer
// ---------------------------------------------------------------------------

fn tokenizeMarkdown(line: []const u8, emitter: *Emitter) void {
    var i: usize = 0;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}

    // ATX Heading: up to 6 '#' followed by space/tab or end of line.
    if (i < line.len and line[i] == '#') {
        var h = i;
        while (h < line.len and line[h] == '#' and (h - i) < 6) : (h += 1) {}
        if (h == line.len or line[h] == ' ' or line[h] == '\t') {
            if (i > 0) emitter.push(0, i, .plain);
            emitter.push(i, line.len, .heading);
            return;
        }
    }

    // Fenced code block delimiter: ``` or ~~~
    if (i + 2 < line.len and
        ((line[i] == '`' and line[i + 1] == '`' and line[i + 2] == '`') or
        (line[i] == '~' and line[i + 1] == '~' and line[i + 2] == '~')))
    {
        if (i > 0) emitter.push(0, i, .plain);
        emitter.push(i, line.len, .comment);
        return;
    }

    if (i > 0) emitter.push(0, i, .plain);

    // Blockquote marker: >
    if (i < line.len and line[i] == '>') {
        emitter.push(i, i + 1, .punctuation);
        i += 1;
    } else if (i + 1 < line.len and (line[i] == '-' or line[i] == '*' or line[i] == '+') and line[i + 1] == ' ') {
        // Unordered list bullet
        emitter.push(i, i + 1, .operator);
        i += 1;
    } else if (i < line.len and isDigit(line[i])) {
        // Ordered list marker: `1. `
        var j = i;
        while (j < line.len and isDigit(line[j])) : (j += 1) {}
        if (j + 1 < line.len and line[j] == '.' and line[j + 1] == ' ') {
            emitter.push(i, j + 1, .number);
            i = j + 1;
        }
    }

    // Inline Markdown elements: `code`, **bold**, __bold__, [text](url)
    while (i < line.len) {
        const c = line[i];

        // Inline code span: `...` (or ``...``)
        if (c == '`') {
            var ticks: usize = 0;
            while (i + ticks < line.len and line[i + ticks] == '`') : (ticks += 1) {}
            var j = i + ticks;
            var found_end: ?usize = null;
            while (j < line.len) {
                if (line[j] == '`') {
                    var close_ticks: usize = 0;
                    while (j + close_ticks < line.len and line[j + close_ticks] == '`') : (close_ticks += 1) {}
                    if (close_ticks == ticks) {
                        found_end = j + close_ticks;
                        break;
                    }
                    j += close_ticks;
                    continue;
                }
                j += utf8SeqLen(line, j);
            }
            const end = found_end orelse line.len;
            emitter.push(i, end, .string);
            i = end;
            continue;
        }

        // Bold span: **...** or __...__
        if ((c == '*' or c == '_') and i + 1 < line.len and line[i + 1] == c) {
            var j = i + 2;
            var found_end: ?usize = null;
            while (j + 1 < line.len) {
                if (line[j] == c and line[j + 1] == c) {
                    found_end = j + 2;
                    break;
                }
                j += utf8SeqLen(line, j);
            }
            if (found_end) |end| {
                emitter.push(i, end, .keyword);
                i = end;
                continue;
            }
        }

        // Markdown link: [text](url)
        if (c == '[') {
            if (findMarkdownLink(line, i)) |link| {
                emitter.push(i, i + 1, .punctuation);
                emitter.push(i + 1, link.close_bracket, .type_name);
                emitter.push(link.close_bracket, link.close_bracket + 2, .punctuation); // ](
                emitter.push(link.close_bracket + 2, link.close_paren, .string);
                emitter.push(link.close_paren, link.close_paren + 1, .punctuation);
                i = link.close_paren + 1;
                continue;
            }
        }

        const step = utf8SeqLen(line, i);
        emitter.push(i, i + step, .plain);
        i += step;
    }
}

const MarkdownLink = struct {
    close_bracket: usize,
    close_paren: usize,
};

fn findMarkdownLink(line: []const u8, open_bracket: usize) ?MarkdownLink {
    var j = open_bracket + 1;
    while (j < line.len and line[j] != ']') {
        if (line[j] == '[') return null;
        j += utf8SeqLen(line, j);
    }
    if (j + 2 >= line.len or line[j] != ']' or line[j + 1] != '(') return null;
    const close_bracket = j;
    var k = j + 2;
    while (k < line.len and line[k] != ')') {
        k += utf8SeqLen(line, k);
    }
    if (k >= line.len or line[k] != ')') return null;
    return .{ .close_bracket = close_bracket, .close_paren = k };
}

// ---------------------------------------------------------------------------
// Shell Tokenizer
// ---------------------------------------------------------------------------

const shell_keywords = [_][]const u8{
    "if",       "then",     "else",     "elif",     "fi",       "for",
    "in",       "do",       "done",     "while",    "until",    "case",
    "esac",     "function", "select",   "time",     "coproc",   "return",
    "exit",     "break",    "continue", "local",    "export",   "readonly",
    "declare",  "typeset",  "unset",    "shift",    "source",   "true",
    "false",
};

const shell_builtins = [_][]const u8{
    "echo",     "printf",   "cd",       "pwd",      "ls",       "cat",
    "grep",     "sed",      "awk",      "find",     "xargs",    "mkdir",
    "rm",       "cp",       "mv",       "chmod",    "chown",    "test",
    "eval",     "exec",     "set",      "trap",     "read",     "wait",
    "kill",     "alias",    "unalias",  "type",     "which",    "command",
    "builtin",
};

fn tokenizeShell(line: []const u8, emitter: *Emitter) void {
    var i: usize = 0;
    while (i < line.len) {
        const c = line[i];

        // Comment: # at start of line or preceded by whitespace / separator
        if (c == '#' and (i == 0 or isSpace(line[i - 1]) or line[i - 1] == ';' or line[i - 1] == '&' or line[i - 1] == '|')) {
            emitter.push(i, line.len, .comment);
            return;
        }

        // Double-quoted string (with escapes)
        if (c == '"') {
            const end = scanQuotedString(line, i, '"', true);
            emitter.push(i, end, .string);
            i = end;
            continue;
        }

        // Single-quoted string (no backslash escapes in POSIX shell)
        if (c == '\'') {
            const end = scanQuotedString(line, i, '\'', false);
            emitter.push(i, end, .string);
            i = end;
            continue;
        }

        // Variable / parameter expansion: $VAR, ${VAR}, $1, $?, $@, $#, $$
        if (c == '$') {
            if (i + 1 < line.len and line[i + 1] == '{') {
                var end = i + 2;
                while (end < line.len and line[end] != '}') {
                    end += utf8SeqLen(line, end);
                }
                if (end < line.len) end += 1;
                emitter.push(i, end, .type_name);
                i = end;
                continue;
            }
            if (i + 1 < line.len and isIdentStart(line[i + 1])) {
                var end = i + 2;
                while (end < line.len and isIdentContinue(line[end])) : (end += 1) {}
                emitter.push(i, end, .type_name);
                i = end;
                continue;
            }
            if (i + 1 < line.len and (isDigit(line[i + 1]) or line[i + 1] == '?' or line[i + 1] == '@' or line[i + 1] == '*' or line[i + 1] == '#' or line[i + 1] == '$' or line[i + 1] == '!')) {
                emitter.push(i, i + 2, .type_name);
                i += 2;
                continue;
            }
            emitter.push(i, i + 1, .operator);
            i += 1;
            continue;
        }

        // Standalone number
        if (isDigit(c) and (i == 0 or isSpace(line[i - 1]) or isOperatorChar(line[i - 1]) or isPunctChar(line[i - 1]))) {
            const end = scanNumber(line, i, false);
            emitter.push(i, end, .number);
            i = end;
            continue;
        }

        // Word: keyword / builtin / plain
        if (isIdentStart(c)) {
            var end = i + 1;
            while (end < line.len and (isIdentContinue(line[end]) or line[end] == '-')) : (end += 1) {}
            const word = line[i..end];
            const kind: TokenKind = if (inList(word, &shell_keywords))
                .keyword
            else if (inList(word, &shell_builtins))
                .builtin
            else
                .plain;
            emitter.push(i, end, kind);
            i = end;
            continue;
        }

        if (isOperatorChar(c)) {
            emitter.push(i, i + 1, .operator);
            i += 1;
            continue;
        }

        if (isPunctChar(c)) {
            emitter.push(i, i + 1, .punctuation);
            i += 1;
            continue;
        }

        const step = utf8SeqLen(line, i);
        emitter.push(i, i + step, .plain);
        i += step;
    }
}

// ---------------------------------------------------------------------------
// Unit Tests
// ---------------------------------------------------------------------------

fn expectToken(line: []const u8, tokens: []const Token, text: []const u8, kind: TokenKind) !void {
    for (tokens) |tok| {
        if (tok.kind == kind and std.mem.eql(u8, line[tok.start..tok.end], text)) {
            return;
        }
    }
    return error.TokenNotFound;
}

fn expectValidCoverage(line: []const u8, tokens: []const Token) !void {
    var cursor: usize = 0;
    for (tokens) |tok| {
        try std.testing.expect(tok.start < tok.end);
        try std.testing.expect(tok.end <= line.len);
        try std.testing.expectEqual(cursor, tok.start);
        cursor = tok.end;
    }
    try std.testing.expectEqual(line.len, cursor);
}

test "Language.fromExtension and name" {
    try std.testing.expectEqual(Language.zig, Language.fromExtension("src/syntax.zig"));
    try std.testing.expectEqual(Language.zig, Language.fromExtension("build.zig.zon"));
    try std.testing.expectEqual(Language.zig, Language.fromExtension("MAIN.ZIG"));
    try std.testing.expectEqual(Language.rust, Language.fromExtension("src/main.rs"));
    try std.testing.expectEqual(Language.python, Language.fromExtension("scripts/run.py"));
    try std.testing.expectEqual(Language.json, Language.fromExtension("/etc/config.json"));
    try std.testing.expectEqual(Language.markdown, Language.fromExtension("README.md"));
    try std.testing.expectEqual(Language.markdown, Language.fromExtension("docs/guide.markdown"));
    try std.testing.expectEqual(Language.shell, Language.fromExtension("deploy.sh"));
    try std.testing.expectEqual(Language.shell, Language.fromExtension("init.bash"));
    try std.testing.expectEqual(Language.shell, Language.fromExtension("env.zsh"));
    try std.testing.expectEqual(Language.shell, Language.fromExtension("/home/user/.zshrc"));
    try std.testing.expectEqual(Language.plain, Language.fromExtension("Makefile"));
    try std.testing.expectEqual(Language.plain, Language.fromExtension("notes.txt"));
    try std.testing.expectEqual(Language.plain, Language.fromExtension(""));

    try std.testing.expectEqualStrings("Plain", Language.plain.name());
    try std.testing.expectEqualStrings("Zig", Language.zig.name());
    try std.testing.expectEqualStrings("Rust", Language.rust.name());
    try std.testing.expectEqualStrings("Python", Language.python.name());
    try std.testing.expectEqualStrings("JSON", Language.json.name());
    try std.testing.expectEqualStrings("Markdown", Language.markdown.name());
    try std.testing.expectEqualStrings("Shell", Language.shell.name());
}

test "SyntaxTheme default, fromAccent, and styleFor" {
    const theme = SyntaxTheme.default;
    const kw_style = theme.styleFor(.keyword);
    try std.testing.expect(kw_style.bold);
    try std.testing.expect(!kw_style.italic);
    try std.testing.expectEqual(@as(u32, theme.keyword), kw_style.fg.?.toU32());

    const heading_style = theme.styleFor(.heading);
    try std.testing.expect(heading_style.bold);
    try std.testing.expectEqual(@as(u32, theme.heading), heading_style.fg.?.toU32());

    const comment_style = theme.styleFor(.comment);
    try std.testing.expect(comment_style.italic);
    try std.testing.expect(!comment_style.bold);
    try std.testing.expectEqual(@as(u32, theme.comment), comment_style.fg.?.toU32());

    const plain_style = theme.styleFor(.plain);
    try std.testing.expect(!plain_style.bold);
    try std.testing.expect(!plain_style.italic);

    const custom = SyntaxTheme.fromAccent(0x00FFAA, 0x33CCFF, 0xF0F0F0, 0x606060);
    try std.testing.expectEqual(@as(u32, 0x00FFAA), custom.keyword);
    try std.testing.expectEqual(@as(u32, 0x33CCFF), custom.type_name);
    try std.testing.expectEqual(@as(u32, 0xF0F0F0), custom.plain);
    try std.testing.expectEqual(@as(u32, 0x606060), custom.comment);
}

test "tokenizeLine plain" {
    var buf: [16]Token = undefined;
    const line = "hello world 123";
    const tokens = tokenizeLine(.plain, line, &buf);
    try std.testing.expectEqual(@as(usize, 1), tokens.len);
    try std.testing.expectEqual(TokenKind.plain, tokens[0].kind);
    try expectValidCoverage(line, tokens);
}

test "tokenizeLine zig" {
    var buf: [64]Token = undefined;
    const line = "pub fn main(x: u32) !void { const s = @import(\"std\"); var n: usize = 0xFF_00 + 1_000; // ok";
    const tokens = tokenizeLine(.zig, line, &buf);
    try expectValidCoverage(line, tokens);
    try expectToken(line, tokens, "pub", .keyword);
    try expectToken(line, tokens, "fn", .keyword);
    try expectToken(line, tokens, "u32", .type_name);
    try expectToken(line, tokens, "void", .type_name);
    try expectToken(line, tokens, "usize", .type_name);
    try expectToken(line, tokens, "@import", .builtin);
    try expectToken(line, tokens, "\"std\"", .string);
    try expectToken(line, tokens, "0xFF_00", .number);
    try expectToken(line, tokens, "1_000", .number);
    try expectToken(line, tokens, "// ok", .comment);

    // Zig multiline string and inline block comment
    const multi = "    \\\\hello \\\"world\\\"";
    const m_tokens = tokenizeLine(.zig, multi, &buf);
    try expectValidCoverage(multi, m_tokens);
    try expectToken(multi, m_tokens, "\\\\hello \\\"world\\\"", .string);

    const blk = "const a /* inline */ = 3.14;";
    const b_tokens = tokenizeLine(.zig, blk, &buf);
    try expectValidCoverage(blk, b_tokens);
    try expectToken(blk, b_tokens, "/* inline */", .comment);
    try expectToken(blk, b_tokens, "3.14", .number);
}

test "tokenizeLine rust" {
    var buf: [64]Token = undefined;
    const line = "pub fn greet<'a>(name: &'a String) -> Option<Vec<u8>> { println!(\"hi {}\", name); /* note */ }";
    const tokens = tokenizeLine(.rust, line, &buf);
    try expectValidCoverage(line, tokens);
    try expectToken(line, tokens, "pub", .keyword);
    try expectToken(line, tokens, "fn", .keyword);
    try expectToken(line, tokens, "'a", .type_name);
    try expectToken(line, tokens, "String", .type_name);
    try expectToken(line, tokens, "Option", .type_name);
    try expectToken(line, tokens, "Vec", .type_name);
    try expectToken(line, tokens, "u8", .type_name);
    try expectToken(line, tokens, "println!", .builtin);
    try expectToken(line, tokens, "\"hi {}\"", .string);
    try expectToken(line, tokens, "/* note */", .comment);
}

test "tokenizeLine python" {
    var buf: [64]Token = undefined;
    const dec = "@dataclass.frozen";
    const d_tokens = tokenizeLine(.python, dec, &buf);
    try expectValidCoverage(dec, d_tokens);
    try expectToken(dec, d_tokens, "@dataclass.frozen", .builtin);

    const line = "def foo(items: list) -> dict: return {\"k\": f'val\\'', \"n\": 0b1010} # comment";
    const tokens = tokenizeLine(.python, line, &buf);
    try expectValidCoverage(line, tokens);
    try expectToken(line, tokens, "def", .keyword);
    try expectToken(line, tokens, "list", .type_name);
    try expectToken(line, tokens, "dict", .type_name);
    try expectToken(line, tokens, "return", .keyword);
    try expectToken(line, tokens, "\"k\"", .string);
    try expectToken(line, tokens, "f'val\\''", .string);
    try expectToken(line, tokens, "0b1010", .number);
    try expectToken(line, tokens, "# comment", .comment);
}

test "tokenizeLine json" {
    var buf: [64]Token = undefined;
    const line = "{\"name\": \"phosphor\", \"count\": -42.5, \"active\": true, \"extra\": null}";
    const tokens = tokenizeLine(.json, line, &buf);
    try expectValidCoverage(line, tokens);
    try expectToken(line, tokens, "\"name\"", .type_name);
    try expectToken(line, tokens, "\"phosphor\"", .string);
    try expectToken(line, tokens, "\"count\"", .type_name);
    try expectToken(line, tokens, "-42.5", .number);
    try expectToken(line, tokens, "true", .keyword);
    try expectToken(line, tokens, "null", .keyword);
}

test "tokenizeLine markdown" {
    var buf: [64]Token = undefined;

    const h = "## Phosphor Syntax";
    const h_tokens = tokenizeLine(.markdown, h, &buf);
    try expectValidCoverage(h, h_tokens);
    try expectToken(h, h_tokens, "## Phosphor Syntax", .heading);

    const body = "- Use `zig test` for **fast** [docs](https://ziglang.org)";
    const b_tokens = tokenizeLine(.markdown, body, &buf);
    try expectValidCoverage(body, b_tokens);
    try expectToken(body, b_tokens, "`zig test`", .string);
    try expectToken(body, b_tokens, "**fast**", .keyword);
    try expectToken(body, b_tokens, "docs", .type_name);
    try expectToken(body, b_tokens, "https://ziglang.org", .string);
}

test "tokenizeLine shell" {
    var buf: [64]Token = undefined;
    const line = "if [ \"$USER\" = 'root' ]; then echo ${HOME} 42; fi # done";
    const tokens = tokenizeLine(.shell, line, &buf);
    try expectValidCoverage(line, tokens);
    try expectToken(line, tokens, "if", .keyword);
    try expectToken(line, tokens, "\"$USER\"", .string);
    try expectToken(line, tokens, "'root'", .string);
    try expectToken(line, tokens, "then", .keyword);
    try expectToken(line, tokens, "echo", .builtin);
    try expectToken(line, tokens, "${HOME}", .type_name);
    try expectToken(line, tokens, "42", .number);
    try expectToken(line, tokens, "fi", .keyword);
    try expectToken(line, tokens, "# done", .comment);
}

test "edge cases: empty lines, unclosed strings, UTF-8, tiny out_buf" {
    var buf: [64]Token = undefined;

    // Empty line across all languages
    const langs = [_]Language{ .plain, .zig, .rust, .python, .json, .markdown, .shell };
    for (langs) |lang| {
        const empty = tokenizeLine(lang, "", &buf);
        try std.testing.expectEqual(@as(usize, 0), empty.len);
    }

    // Unclosed string and block comment
    const unclosed = "const s = \"unterminated \\\"string";
    const u_tokens = tokenizeLine(.zig, unclosed, &buf);
    try expectValidCoverage(unclosed, u_tokens);
    try expectToken(unclosed, u_tokens, "\"unterminated \\\"string", .string);

    const unclosed_blk = "let x = 1; /* unclosed comment";
    const ub_tokens = tokenizeLine(.rust, unclosed_blk, &buf);
    try expectValidCoverage(unclosed_blk, ub_tokens);
    try expectToken(unclosed_blk, ub_tokens, "/* unclosed comment", .comment);

    // Arbitrary UTF-8 (emoji, CJK, accented) — never splits multi-byte sequences
    const utf8_line = "const greeting = \"こんにちは 🚀 café\"; // 日本語コメント";
    const utf8_tokens = tokenizeLine(.zig, utf8_line, &buf);
    try expectValidCoverage(utf8_line, utf8_tokens);
    for (utf8_tokens) |tok| {
        try std.testing.expect(std.unicode.utf8ValidateSlice(utf8_line[tok.start..tok.end]));
    }

    // Tiny out_buf capacity: zero panics, valid slices
    var zero_buf: [0]Token = undefined;
    try std.testing.expectEqual(@as(usize, 0), tokenizeLine(.zig, "pub fn main() void {}", &zero_buf).len);

    var tiny_buf: [2]Token = undefined;
    const tiny = tokenizeLine(.zig, "pub fn main() void {}", &tiny_buf);
    try std.testing.expectEqual(@as(usize, 2), tiny.len);
    try std.testing.expect(tiny[0].start < tiny[0].end);
    try std.testing.expect(tiny[1].start < tiny[1].end);
    try std.testing.expect(tiny[0].end <= tiny[1].start);
}
