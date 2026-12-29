package main

import "core:testing"

@(test)
markdown_link_ranges :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	source :=
		"🚲 **[[Note]]** [[Note#Heading]] [[Note|Label]] [[Category/Note]]\r\n" +
		"[site](https://a/b_(c) \"title\") [note](<file name.md>)"
	links := parse_links(source)
	testing.expect_value(t, len(links), 6)
	if len(links) != 6 {return}
	expected := []string {
		"Note",
		"Note#Heading",
		"Note",
		"Category/Note",
		"https://a/b_(c)",
		"file name.md",
	}
	for link, i in links {
		testing.expect_value(t, link.target, expected[i])
		testing.expect_value(t, link.wiki, i < 4)
	}
	testing.expect_value(t, source[links[2].start:links[2].end], "[[Note|Label]]")
	testing.expect_value(t, source[links[5].start:links[5].end], "[note](<file name.md>)")
}

@(test)
markdown_literal_links :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	source :=
		"\\[[escaped]] `[ignored](file)` ```" +
		"\n~~~odin\r\n[[in code]]\r\n~~~\r\n" +
		"\n````\n```\n[[still in code]]\n````\n[yes](ok.md)\n" +
		"[bad](https://a\x1b]8;;oops\x07) [[bad\x00wiki]] [[unfinished"
	links := parse_links(source)
	testing.expect_value(t, len(links), 1)
	if len(links) == 1 {testing.expect_value(t, links[0].target, "ok.md")}
}
