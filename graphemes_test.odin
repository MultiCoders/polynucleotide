package main

import "core:testing"

@(test)
grapheme_steps :: proc(t: ^testing.T) {
	source := "x\r\ne\u0301界👩🏽‍💻🇵🇱🇫🇷!"
	cursor := 0
	clusters := []string {
		"x",
		"\r\n",
		"e\u0301",
		"界",
		"👩🏽‍💻",
		"🇵🇱",
		"🇫🇷",
		"!",
	}
	widths := []int{1, 1, 1, 2, 2, 2, 2, 1}
	for cluster, i in clusters {
		after := next_char(source, cursor)
		testing.expect_value(t, source[cursor:after], cluster)
		testing.expect_value(t, grapheme_width(cluster), widths[i])
		testing.expect_value(t, prev_char(source, after), cursor)
		cursor = after
	}
	testing.expect_value(t, next_char(source, len(source)), len(source))
	testing.expect_value(t, prev_char(source, 0), 0)
	testing.expect_value(t, grapheme_width("❤️"), 2)
}
