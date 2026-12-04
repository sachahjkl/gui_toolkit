package tk_svg

// Style sheets: the rules of a drawing's <style> elements, matched to its elements. A diagram's colours are often there
// only (Mermaid's are: `#id .node rect {fill: ...}`). What is read: selectors of tags, `#id`, `.class` and `*`, joined by
// the descendant and child combinators, in lists; declarations, `!important` among them; specificity, then order.
// A selector with anything else (`:hover`, `[attr]`, `+`, `~`) matches nothing; @-rules (`@keyframes`, `@media`) are
// skipped whole.

import "core:slice"
import "core:strings"

@(private)
Css_Part :: struct {
	tag:     string,     // "" or "*": any
	id:      string,
	classes: []string,
	child:   bool,       // joined to the part before it by `>`, not by a space
}

@(private)
Css_Decl :: struct {
	key, value: string,
	important:  bool,
}

@(private)
Css_Rule :: struct {
	parts:       []Css_Part,
	specificity: int,      // ids, classes, tags: 10000, 100, 1 each
	order:       int,
	decls:       []Css_Decl,
}

// Every <style> under `n`, read into p.rules (temp memory).
@(private)
collect_sheets :: proc(p: ^Parser, n: ^Node) {
	if n.name == "style" {
		sheet_read(p, n.text)
		return
	}
	for c in n.children { collect_sheets(p, c) }
}

@(private)
sheet_read :: proc(p: ^Parser, src: string) {
	s := strip_comments(src)
	i := 0
	for i < len(s) {
		for i < len(s) && is_space(s[i]) { i += 1 }
		if i >= len(s) { break }
		if s[i] == '@' {
			// (an @-rule: to its `;`, or its block and the blocks in it)
			semi := strings.index_byte(s[i:], ';')
			open := strings.index_byte(s[i:], '{')
			if open < 0 || (semi >= 0 && semi < open) {
				i = semi < 0 ? len(s) : i + semi + 1
				continue
			}
			depth := 0
			j := i + open
			for j < len(s) {
				if s[j] == '{' { depth += 1 } else if s[j] == '}' { depth -= 1; if depth == 0 { j += 1; break } }
				j += 1
			}
			i = j
			continue
		}
		open := strings.index_byte(s[i:], '{')
		if open < 0 { break }
		close := strings.index_byte(s[i + open:], '}')
		if close < 0 { break }
		selectors := s[i:][:open]
		body := s[i + open + 1:][:close - 1]
		i += open + close + 1
		decls := decls_read(body)
		if len(decls) == 0 { continue }
		for sel in strings.split(selectors, ",", context.temp_allocator) {
			parts, spec, ok := selector_read(sel)
			if !ok { continue }
			append(&p.rules, Css_Rule{parts = parts, specificity = spec, order = len(p.rules), decls = decls})
		}
	}
}

@(private)
strip_comments :: proc(s: string) -> string {
	if strings.index(s, "/*") < 0 { return s }
	b := strings.builder_make(context.temp_allocator)
	rest := s
	for {
		at := strings.index(rest, "/*")
		if at < 0 { strings.write_string(&b, rest); break }
		strings.write_string(&b, rest[:at])
		end := strings.index(rest[at + 2:], "*/")
		if end < 0 { break }
		rest = rest[at + 2 + end + 2:]
	}
	return strings.to_string(b)
}

// `key: value; ...` (a style attribute's, or a rule's body).
@(private)
decls_read :: proc(body: string) -> []Css_Decl {
	out := make([dynamic]Css_Decl, context.temp_allocator)
	for d in strings.split(body, ";", context.temp_allocator) {
		colon := strings.index_byte(d, ':')
		if colon <= 0 { continue }
		key := strings.trim_space(d[:colon])
		value := strings.trim_space(d[colon + 1:])
		important := false
		if bang := strings.index_byte(value, '!'); bang >= 0 {
			important = strings.trim_space(value[bang + 1:]) == "important"
			value = strings.trim_space(value[:bang])
		}
		if key != "" { append(&out, Css_Decl{key, value, important}) }
	}
	return out[:]
}

@(private)
selector_read :: proc(sel: string) -> (parts: []Css_Part, specificity: int, ok: bool) {
	t, _ := strings.replace_all(sel, ">", " > ", context.temp_allocator)
	out := make([dynamic]Css_Part, context.temp_allocator)
	child := false
	for word in strings.fields(t, context.temp_allocator) {
		if word == ">" {
			if len(out) == 0 { return nil, 0, false }
			child = true
			continue
		}
		if strings.index_any(word, ":[+~()") >= 0 { return nil, 0, false }
		part := Css_Part{child = child}
		child = false
		classes := make([dynamic]string, context.temp_allocator)
		i := 0
		for i < len(word) && word[i] != '.' && word[i] != '#' { i += 1 }
		part.tag = word[:i]
		if part.tag != "" && part.tag != "*" { specificity += 1 }
		for i < len(word) {
			kind := word[i]
			j := i + 1
			for j < len(word) && word[j] != '.' && word[j] != '#' { j += 1 }
			name := word[i + 1:j]
			if name == "" { return nil, 0, false }
			if kind == '#' { part.id = name; specificity += 10000 } else { append(&classes, name); specificity += 100 }
			i = j
		}
		part.classes = classes[:]
		append(&out, part)
	}
	if len(out) == 0 || child { return nil, 0, false }
	return out[:], specificity, true
}

@(private)
part_matches :: proc(part: Css_Part, n: ^Node) -> bool {
	if part.tag != "" && part.tag != "*" && part.tag != n.name { return false }
	if part.id != "" {
		id, _ := attr(n, "id")
		if id != part.id { return false }
	}
	if len(part.classes) > 0 {
		cls, _ := attr(n, "class")
		have := strings.fields(cls, context.temp_allocator)
		for c in part.classes { if !slice.contains(have, c) { return false } }
	}
	return true
}

// (a descendant part is matched by the nearest ancestor that fits: a selector that needs a farther one, past a child
// combinator, is missed; the style sheets of drawings do not write those)
@(private)
rule_matches :: proc(parts: []Css_Part, n: ^Node) -> bool {
	i := len(parts) - 1
	if !part_matches(parts[i], n) { return false }
	cur := n
	for i > 0 {
		child := parts[i].child
		i -= 1
		cur = cur.parent
		if child {
			if cur == nil || !part_matches(parts[i], cur) { return false }
		} else {
			for cur != nil && !part_matches(parts[i], cur) { cur = cur.parent }
			if cur == nil { return false }
		}
	}
	return true
}

// The declarations of the rules that match `n`, by specificity then order (temp memory): the `important` ones apart,
// they win over the style attribute.
@(private)
sheet_decls :: proc(p: ^Parser, n: ^Node) -> (normal, important: []Css_Decl) {
	if len(p.rules) == 0 { return }
	hits := make([dynamic]^Css_Rule, context.temp_allocator)
	for &r in p.rules { if rule_matches(r.parts, n) { append(&hits, &r) } }
	if len(hits) == 0 { return }
	slice.sort_by(hits[:], proc(a, b: ^Css_Rule) -> bool {
		return a.specificity != b.specificity ? a.specificity < b.specificity : a.order < b.order
	})
	nd := make([dynamic]Css_Decl, context.temp_allocator)
	id := make([dynamic]Css_Decl, context.temp_allocator)
	for r in hits { for d in r.decls { append(d.important ? &id : &nd, d) } }
	return nd[:], id[:]
}
