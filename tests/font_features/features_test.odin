// The OpenType features of a face (font.face_features), applied (with_features, styled_face) and stored as a
// preference (features_parse, features_format), on the embedded Paper Mono.
//   odin run tools/run_tests -- font_features
package font_features_test

import "core:testing"
import "gt:font"

@(private = "file")
find :: proc(list: []font.Feature_Info, tag: [4]u8) -> (font.Feature_Info, bool) {
	for f in list { if f.tag == tag { return f, true } }
	return {}, false
}

// Paper Mono advertises its stylistic sets and character variants with their own names (FeatureParams), and the
// shaping tables a person never toggles (ccmp, locl, mark, mkmk, rvrn, aalt) are left out.
@(test)
paper_mono_names_its_features :: proc(t: ^testing.T) {
	s: font.State
	font.init(&s)
	defer font.destroy(&s)
	mono, ok := font.load_embedded(&s, font.FALLBACK_MONO_DATA)
	if !testing.expect(t, ok, "Paper Mono loads") { return }
	testing.expect_value(t, font.family_of(&s, mono), font.PAPER_MONO_FAMILY)
	testing.expect(t, font.face_embedded(&s, mono), "an embedded face says so")

	feats := font.face_features(&s, mono)
	defer font.face_features_free(feats)
	names := [?]struct { tag: [4]u8, name: string }{
		{{'c', 'v', '0', '1'}, "Single-story a"},
		{{'s', 's', '0', '1'}, "Coding ligatures"},
		{{'s', 's', '0', '2'}, "Duospace glyphs"},
		{{'s', 's', '0', '3'}, "Narrow space"},
		{{'s', 's', '0', '4'}, "Small arrows"},
		{{'z', 'e', 'r', 'o'}, "Slashed zero"},
	}
	for n in names {
		tag := n.tag
		f, has := find(feats, tag)
		if testing.expectf(t, has, "%s present", string(tag[:])) { testing.expect_value(t, f.name, n.name) }
	}
	if f, has := find(feats, {'c', 'v', '0', '1'}); has { testing.expect_value(t, f.sample, "Paper") }
	for bad in ([?][4]u8{{'c', 'c', 'm', 'p'}, {'l', 'o', 'c', 'l'}, {'m', 'a', 'r', 'k'}, {'r', 'v', 'r', 'n'}, {'a', 'a', 'l', 't'}}) {
		b := bad
		_, has := find(feats, b)
		testing.expectf(t, !has, "internal tag %s left out", string(b[:]))
	}
}

// Paper Mono's defaults change its glyphs (slashed zero, single-story a), its bold is its own weight, and a cascade of
// features stays one when made bold.
@(test)
paper_mono_defaults_shape :: proc(t: ^testing.T) {
	s: font.State
	font.init(&s)
	defer font.destroy(&s)
	mono, ok := font.load_embedded(&s, font.FALLBACK_MONO_DATA)
	if !testing.expect(t, ok, "Paper Mono loads") { return }
	defaults := font.default_features(&s, mono)
	testing.expect_value(t, len(defaults), len(font.PAPER_MONO_DEFAULT_FEATURES))
	modern := font.with_features(&s, mono, defaults)
	testing.expect_value(t, font.features_base(&s, modern), mono)
	testing.expect_value(t, font.with_features(&s, modern, nil), mono)
	bold := font.styled_face(&s, modern, true, false)
	testing.expect(t, bold != modern, "styled_face makes a feature cascade bold")
	testing.expect_value(t, font.styled_face(&s, modern, true, false), bold)

	raw := font.shape(&s, mono, 16, "0a")
	defer font.shaped_destroy(&raw)
	mod := font.shape(&s, modern, 16, "0a")
	defer font.shaped_destroy(&mod)
	if testing.expect(t, len(raw.glyphs) == 2 && len(mod.glyphs) == 2, "two glyphs") {
		testing.expect(t, raw.glyphs[0].id != mod.glyphs[0].id, "zero swaps the 0")
		testing.expect(t, raw.glyphs[1].id != mod.glyphs[1].id, "cv01 swaps the a")
	}
}

// A list of features as a preference stores it reads back the same: on, off and a value.
@(test)
features_round_trip :: proc(t: ^testing.T) {
	parsed := font.features_parse("cv01, zero=1, -ss01, salt=3, +ss02, cv01=0")
	testing.expect_value(t, font.features_format(parsed), "-cv01,zero,-ss01,salt=3,ss02")
	testing.expect_value(t, len(font.features_parse("  ")), 0)
	testing.expect_value(t, len(font.features_parse("toolong,ab")), 0)
	testing.expect(t, font.feature_on(parsed, {'z', 'e', 'r', 'o'}, false), "zero on")
	testing.expect(t, !font.feature_on(parsed, {'s', 's', '0', '1'}, true), "ss01 off")
	testing.expect(t, font.feature_on(parsed, {'c', 'a', 'l', 't'}, true), "calt by its default")
}
