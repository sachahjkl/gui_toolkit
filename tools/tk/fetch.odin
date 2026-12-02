// What is downloaded, each file pinned by SHA-256: the emoji font, Unicode's emoji data.
package tk

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:time"
import fsx "../../src/fsx"
import toolbox "../../src/toolbox"

Pinned :: struct {
	name, url, sha256: string,
}

// Noto Color Emoji (COLR v1), the font of the built-in emoji (font.set_emoji_source). Source: Google Fonts' build (SIL OFL 1.1,
// https://github.com/google/fonts/tree/main/ofl/notocoloremoji), the font googlefonts/noto-emoji produces: COLR v1 / CPAL outlines
// plus an OT-SVG table (googlefonts/noto-emoji does not keep built fonts in its tree). Result: the same font without its `SVG `
// table (20 MB of the 25 MB; the paint trees in COLR draw the same emoji and font/colr*.odin does not read SVG). Nothing else
// changes: tables are copied byte for byte, the directory is rebuilt and head.checkSumAdjustment computed again.
EMOJI_COMMIT :: "142c8963e7606b510c93a644c82a4c4cdeae6ef9"   // google/fonts, "Add updated emoji 18 font with the correct version in name table"
EMOJI_BASE :: "https://raw.githubusercontent.com/google/fonts/" + EMOJI_COMMIT + "/ofl/notocoloremoji/"
EMOJI_DEST :: "build/emoji"
// Where the source font is kept between runs, in the system's temporary folder.
EMOJI_CACHE :: "wren-emoji-src"
EMOJI_DROPPED_TABLE :: "SVG "
@(rodata) EMOJI_SOURCE := Pinned{"NotoColorEmoji-Regular.ttf", EMOJI_BASE + "NotoColorEmoji-Regular.ttf", "4d82a18d8d95f60ba883ce242bbadbf84a576e987745dd7ba38d71c67cff2d73"}
@(rodata) EMOJI_LICENCE := Pinned{"OFL.txt", EMOJI_BASE + "OFL.txt", "ac564676d10054a8445923dfc2dfb13c042d97888bd27c1b6ec6dfe89a9d8d62"}
@(rodata) EMOJI_RESULT := Pinned{"NotoColorEmoji-COLRv1.ttf", "", "307e7d40ee1e5e9415abe3301bb6e2204b1045113ea0ee566a758faa6e9f6d13"}
// Unicode 18.0: what the shaping tests and font/emoji_data.odin use.
@(rodata) UNICODE_FILES := [?]Pinned {
	{"emoji-test.txt", "https://www.unicode.org/Public/18.0.0/emoji/emoji-test.txt", "8f3735cda1f92a779d78af67cf86066bb1f07143dc22f2ac29394d9bc57ab21a"},
	{"emoji-data.txt", "https://www.unicode.org/Public/18.0.0/ucd/emoji/emoji-data.txt", "80d00f8e616a0ef27fd6b8de3b758c06383b5d917e2977709578e68baf733bf1"},
}
BYTES_PER_KIB :: 1024

// The sfnt header and table directory.
SFNT_HEADER :: 12
SFNT_RECORD :: 16
// head.checkSumAdjustment: at this offset in head, the whole font's checksum taken from this.
HEAD_ADJUSTMENT :: 8
SFNT_CHECKSUM_MAGIC :: 0xB1B0AFBA

Emoji_Options :: struct {
	dest:    string,
	unicode: bool,   // emoji-test.txt and emoji-data.txt too
	quiet:   bool,   // say nothing but why it failed
}

temp_folder :: proc() -> string {
	t, _ := os.temp_directory(context.temp_allocator)
	return t
}

// Creates a per-process unique temporary directory under the system temp folder so concurrent runs never collide.
unique_temp_dir :: proc(prefix: string) -> (dir: string, err: os.Error) {
	dir = join({temp_folder(), fmt.tprintf("%s-%d-%d", prefix, os.get_pid(), time.tick_now()._nsec)})
	err = os.make_directory_all(dir)
	if err == .Exist { err = nil }
	return
}

// Copies `src` to a sibling temp file in `dst`'s folder, verifies SHA-256, sets +x on Unix when requested, and renames into place.
install_pinned_file :: proc(src, dst, sha256: string, executable := false) -> string {
	tmp := fmt.tprintf("%s.%d.%d.tmp", dst, os.get_pid(), time.tick_now()._nsec)
	defer _ = os.remove(tmp)
	if err := os.copy_file(tmp, src); err != nil {
		return fmt.tprintf("%s cannot be written: %v", dst, err)
	}
	if got, ok := toolbox.sha256_file(tmp); !ok || got != sha256 {
		return fmt.tprintf("%s does not match its pinned SHA-256 (%s)", filepath.base(dst), got)
	}
	when ODIN_OS != .Windows {
		if executable {
			if err := os.chmod(tmp, SHOKADO_TOOL_MODE); err != nil {
				return fmt.tprintf("%s cannot be made executable: %v", dst, err)
			}
		}
	} else {
		_ = executable
	}
	if !fsx.replace(tmp, dst, false) {
		return fmt.tprintf("%s cannot be replaced", dst)
	}
	return ""
}

fetch_emoji :: proc(o: Emoji_Options) -> string {
	_ = os.make_directory_all(o.dest)
	cache := join({temp_folder(), EMOJI_CACHE})
	_ = os.make_directory_all(cache)
	dst := join({o.dest, EMOJI_RESULT.name})
	if sum, ok := toolbox.sha256_file(dst); ok && sum == EMOJI_RESULT.sha256 {
		if !o.quiet { fmt.printfln("%s: as pinned", EMOJI_RESULT.name) }
	} else {
		src := join({cache, fmt.tprintf("%s-%s", EMOJI_COMMIT, EMOJI_SOURCE.name)})
		if why := toolbox.download_pinned(EMOJI_SOURCE.url, src, EMOJI_SOURCE.sha256, quiet = o.quiet); why != "" { return why }
		font, err := os.read_entire_file(src, context.allocator)
		if err != nil { return fmt.tprintf("%s cannot be read", src) }
		defer delete(font)
		stripped, why := strip_table(font, EMOJI_DROPPED_TABLE)
		if why != "" { return why }
		defer delete(stripped)
		if os.write_entire_file(dst, stripped) != nil { return fmt.tprintf("%s cannot be written", dst) }
		if got := toolbox.sha256_hex(stripped); got != EMOJI_RESULT.sha256 {
			_ = os.remove(dst)
			return fmt.tprintf("%s: SHA-256 mismatch after stripping (%s, expected %s)", EMOJI_RESULT.name, got, EMOJI_RESULT.sha256)
		}
		if !o.quiet { fmt.printfln("%s: %d KiB", EMOJI_RESULT.name, (len(stripped) + BYTES_PER_KIB / 2) / BYTES_PER_KIB) }
	}
	if why := toolbox.download_pinned(EMOJI_LICENCE.url, join({o.dest, EMOJI_LICENCE.name}), EMOJI_LICENCE.sha256, quiet = o.quiet); why != "" { return why }
	if o.unicode {
		for u in UNICODE_FILES {
			if why := toolbox.download_pinned(u.url, join({o.dest, u.name}), u.sha256, quiet = o.quiet); why != "" { return why }
		}
	}
	return ""
}

be32 :: proc(b: []byte, o: int) -> u32 { return u32(b[o]) << 24 | u32(b[o + 1]) << 16 | u32(b[o + 2]) << 8 | u32(b[o + 3]) }
put16 :: proc(b: []byte, o: int, v: int) { b[o], b[o + 1] = u8(v >> 8), u8(v) }
put32 :: proc(b: []byte, o: int, v: u32) { b[o], b[o + 1], b[o + 2], b[o + 3] = u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v) }
align4 :: proc(n: u32) -> int { return int((n + 3) & ~u32(3)) }

// The sfnt checksum: the sum of the big-endian 32-bit words, the last one padded with zeros.
sfnt_sum :: proc(b: []byte) -> (s: u32) {
	for i := 0; i < len(b); i += 4 {
		w: u32
		for k in 0 ..< 4 { w = w << 8 | (i + k < len(b) ? u32(b[i + k]) : 0) }
		s += w
	}
	return
}

// The font `src` without its table `drop`: the other tables copied byte for byte (each on 4 bytes), the directory rebuilt and
// head.checkSumAdjustment computed again. why != "": the font has no such table, or is not one.
strip_table :: proc(src: []byte, drop: string, allocator := context.allocator) -> (out: []byte, why: string) {
	if len(src) < SFNT_HEADER { return nil, "not a font" }
	n := int(src[4]) << 8 | int(src[5])
	if len(src) < SFNT_HEADER + SFNT_RECORD * n { return nil, "its table directory is cut short" }
	keep := make([dynamic]int, context.temp_allocator)
	for i in 0 ..< n {
		o := SFNT_HEADER + SFNT_RECORD * i
		if string(src[o:o + 4]) == drop { continue }
		if int(be32(src, o + 8)) + int(be32(src, o + 12)) > len(src) { return nil, "a table lies outside the font" }
		append(&keep, o)
	}
	if len(keep) == n { return nil, fmt.tprintf("no %s table in the source font", drop) }
	m, po, es := len(keep), 1, 0
	for po * 2 <= m { po *= 2; es += 1 }
	dir := SFNT_HEADER + SFNT_RECORD * m
	total := dir
	for o in keep { total += align4(be32(src, o + 12)) }
	out = make([]byte, total, allocator)
	copy(out[:4], src[:4])
	put16(out, 4, m)
	put16(out, 6, po * SFNT_RECORD)
	put16(out, 8, es)
	put16(out, 10, m * SFNT_RECORD - po * SFNT_RECORD)
	pos, head := dir, -1
	for o, i in keep {
		d := SFNT_HEADER + SFNT_RECORD * i
		copy(out[d:d + SFNT_RECORD], src[o:o + SFNT_RECORD])
		off, size := int(be32(src, o + 8)), be32(src, o + 12)
		put32(out, d + 8, u32(pos))
		copy(out[pos:pos + int(size)], src[off:off + int(size)])
		if string(src[o:o + 4]) == "head" { head = pos }
		pos += align4(size)
	}
	if head < 0 { delete(out, allocator); return nil, "no head table" }
	put32(out, head + HEAD_ADJUSTMENT, 0)
	put32(out, head + HEAD_ADJUSTMENT, SFNT_CHECKSUM_MAGIC - sfnt_sum(out))
	return out, ""
}
