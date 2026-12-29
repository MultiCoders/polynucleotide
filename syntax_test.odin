package main

import "core:strings"
import "core:testing"

@(test)
syntax_language_names :: proc(t: ^testing.T) {
	testing.expect_value(t, language_named("  {.Py #example}"), Language.Python)
	testing.expect_value(t, language_named("c++ title"), Language.Cpp)
	testing.expect_value(t, language_named(".HPP"), Language.Cpp)
	testing.expect_value(t, language_named("TSX"), Language.TypeScript)
	testing.expect_value(t, language_named("sh"), Language.Shell)
	testing.expect_value(t, language_named(""), Language.Unknown)
	testing.expect_value(t, language_named("pythonish"), Language.Unknown)
}

@(test)
syntax_source_ranges :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	cases := []struct {
		language:    Language,
		text, token: string,
		style:       Syntax,
	} {
		{.Unknown, "if // 42", "if // 42", .Plain},
		{.Odin, "render :: proc()", "render", .Function},
		{.Odin, "render :: proc()", "proc", .Keyword},
		{.Odin, "x := 1", ":=", .Operator},
		{.Odin, "for item in items", "in", .Operator},
		{.Odin, "x -> int", "->", .Punctuation},
		{.Odin, "π : f64 = 3.14e-2", "f64", .Type},
		{.Odin, "π : f64 = 3.14e-2", "3.14e-2", .Number},
		{.Odin, "x := `//\n/*\n`", "`//\n/*\n`", .String},
		{
			.Odin,
			"/* outer /* nested */\r\n outer */ x",
			"/* outer /* nested */\r\n outer */",
			.Comment,
		},
		{.Odin, "/* unfinished\nπ", "π", .Comment},
		{.Nix, "let my-pkg = 1; in my-pkg", "my-pkg", .Member},
		{.Nix, "let x = ''\n#foo\n'';", "''\n#foo\n''", .String},
		{.Nix, "x // y", "//", .Operator},
		{.C, "#include <stdio.h>", "#include", .Directive},
		{.C, "in = 1;", "in", .Plain},
		{.Cpp, "namespace example {}", "namespace", .Keyword},
		{.Cpp, "const char* s = \"\\\"//\";", "\\\"", .Escape},
		{.Python, "n // 2 # integer", "//", .Operator},
		{.Python, "'''abc\n#def'''", "'''abc\n#def'''", .String},
		{.Python, "def café():", "café", .Function},
		{.Python, "\"oops\nreturn", "return", .Keyword},
		{.Shell, "echo $# && echo 2", "2", .Number},
		{.Shell, "echo '#no' # yes", "# yes", .Comment},
		{.JavaScript, "obj.field", "field", .Member},
		{.TypeScript, "const n: number = 1", "number", .Type},
		{.Rust, "fn f<'a>(x: &'a str)", "str", .Type},
		{.Go, "func main() {}", "main", .Function},
		{.Java, "public class Example", "class", .Keyword},
		{.VHDL, "EnTiTy foo is -- port", "EnTiTy", .Keyword},
		{.VHDL, "clk'event -- 1", "-- 1", .Comment},
		{.JSON, "{\"x\": false}", "\"x\"", .Member},
		{.YAML, "build-args: []", "build-args", .Member},
		{.TOML, "enabled = true", "true", .Number},
		{.Typst, "#let x = 5", "let", .Keyword},
		{.SQL, "SeLeCt 'It''s' -- done", "SeLeCt", .Keyword},
	}
	for example in cases {
		colors := highlight_code(example.text, example.language)
		testing.expect_value(t, len(colors), len(example.text))
		start := strings.index(example.text, example.token)
		for color in colors[start:start + len(example.token)] {
			testing.expect(t, color == example.style, example.text)
		}
	}
}

@(test)
syntax_partial_input :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	text := "#let x = 1e-2; /* open */\r\n'''\n#x''' \"hi\\π\"\n`raw` @y --"
	for language in Language {
		for end in 0 ..= len(text) {
			testing.expect_value(t, len(highlight_code(text[:end], language)), end)
		}
	}
}
