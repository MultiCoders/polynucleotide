package main

import "core:os"
import "core:strings"

Syntax :: enum u8 {
	Plain,
	Keyword,
	Operator,
	Type,
	Number,
	String,
	Comment,
	Function,
	Directive,
	Member,
	Punctuation,
	Escape,
	Heading1,
	Heading2,
	Heading3,
	Heading4,
	Heading5,
	Heading6,
	List,
	Checked,
	Link,
	URL,
	Inline_Code,
	Block_Code,
}

Language :: enum {
	Unknown,
	Odin,
	Nix,
	C,
	Cpp,
	Python,
	Shell,
	JavaScript,
	TypeScript,
	Rust,
	Go,
	Java,
	VHDL,
	JSON,
	YAML,
	TOML,
	Typst,
	SQL,
}

source_language :: proc(buffer: ^Buffer) -> Language {
	return language_named(os.ext(buffer.disk.path))
}

language_named :: proc(name: string) -> Language {
	info := name
	first, _ := strings.fields_iterator(&info)
	label := strings.to_lower(strings.trim(first, "{}."), context.temp_allocator)
	switch label {
	case "odin":
		return .Odin
	case "nix", "nixos":
		return .Nix
	case "c", "h":
		return .C
	case "c++", "cpp", "cc", "cxx", "hpp", "hh", "hxx":
		return .Cpp
	case "python", "py", "pyi", "python3", "py3":
		return .Python
	case "shell", "sh", "bash", "zsh", "bashrc", "zshrc", "fish":
		return .Shell
	case "javascript", "js", "jsx", "mjs", "cjs":
		return .JavaScript
	case "typescript", "ts", "tsx", "mts", "cts":
		return .TypeScript
	case "rust", "rs":
		return .Rust
	case "go", "golang":
		return .Go
	case "java":
		return .Java
	case "vhdl", "vhd":
		return .VHDL
	case "json", "jsonc", "json5":
		return .JSON
	case "yaml", "yml":
		return .YAML
	case "toml":
		return .TOML
	case "typst", "typ":
		return .Typst
	case "sql", "sqlite", "mysql", "postgres", "postgresql":
		return .SQL
	}
	return .Unknown
}

// Keep each language's reserved words separate. For example, "in" is a keyword
// in Python, a port direction in VHDL and an ordinary identifier in C.
@(private, rodata)
CODE_KEYWORDS := #partial [Language]string {
	.Odin       = `package import foreign using proc defer return or_return if else when switch case where
		break or_break fallthrough for do continue or_continue cast transmute
		auto_cast struct enum union map bit_set matrix bit_field distinct dynamic`,
	.Nix        = "assert else if in inherit let or rec then with",
	.C          = `auto break case const continue default do else enum extern for goto if inline register
		restrict return sizeof static struct switch typedef union volatile while`,
	.Cpp        = `alignas alignof asm catch class constexpr consteval constinit concept decltype delete
		explicit export friend mutable namespace new noexcept operator override private
		protected public requires template this throw try typename using virtual`,
	.Python     = `and as assert async await break class continue def del elif else except finally for from
		global if import in is lambda match case nonlocal not or pass raise return try while
		with yield`,
	.Shell      = `if then elif else fi case esac in for while until do done function select time export
		local declare readonly return break continue exit`,
	.JavaScript = `as async await break case catch class const continue debugger default delete do else
		export extends finally for from function if import in instanceof let new of return
		static super switch this throw try typeof var void while with yield`,
	.TypeScript = `abstract declare enum implements infer interface is keyof module namespace private
		protected public readonly satisfies type`,
	.Rust       = `as async await break const continue crate dyn else enum extern fn for if impl in let
		loop match mod move mut pub ref return self static struct super trait type unsafe use
		where while`,
	.Go         = `break case chan const continue default defer else fallthrough for func go goto if import
		interface map package range return select struct switch type var`,
	.Java       = `abstract assert break case catch class const continue default do else enum extends final
		finally for if implements import instanceof interface native new package private
		protected public record return static strictfp super switch synchronized this throw
		throws transient try var volatile while yield`,
	.VHDL       = `abs access after alias all and architecture array assert attribute begin block body
		buffer bus case component configuration constant disconnect downto else elsif end entity
		exit file for function generate generic group guarded if impure in inertial inout is
		label library linkage literal loop map mod nand new next nor not of on open or others
		out package port postponed procedure process pure range record register reject rem
		report return rol ror select severity shared signal sla sll sra srl subtype then to
		transport type unaffected units until use variable wait when while with xnor xor`,
	.Typst      = "and as break context continue else for if import in include let not or return set show while",
	.SQL        = `all alter and as asc begin between by case check column commit create cross database
		default delete desc distinct drop else end except exists foreign from full group having
		if in index inner insert into is join key left like limit not on or order outer primary
		references returning right rollback select set table then union unique update values
		view when where with`,
}

@(private, rodata)
CODE_TYPES := #partial [Language]string {
	.Odin       = `any bool b8 b16 b32 b64 byte complex64 complex128 cstring f16 f32 f64 i8 i16 i32 i64
		i128 int rawptr rune string typeid u8 u16 u32 u64 u128 uint uintptr`,
	.C          = `bool char double float int long short signed size_t unsigned void int8_t int16_t int32_t
		int64_t uint8_t uint16_t uint32_t uint64_t`,
	.Cpp        = "string wchar_t",
	.Python     = "bool bytes dict float int list object set str tuple",
	.TypeScript = "any boolean never number object string symbol unknown bigint",
	.Rust       = "bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize",
	.Go         = `any bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune
		string uint uint8 uint16 uint32 uint64 uintptr`,
	.Java       = "boolean byte char double float int long short void",
	.VHDL       = `bit bit_vector boolean character integer natural positive real signed std_logic
		std_logic_vector string time unsigned`,
	.SQL        = `bigint blob boolean char date decimal double float int integer numeric real text time
		timestamp varchar`,
}

// Build the lookup once per source region. Repeatedly searching a list per
// identifier is expensive when redrawing a whole file on every keystroke.
code_words :: proc(language: Language) -> map[string]Syntax {
	words := make(map[string]Syntax, 128)
	add :: proc(words: ^map[string]Syntax, list: string, style: Syntax) {
		remaining := list
		for word in strings.fields_iterator(&remaining) {
			words[word] = style
		}
	}
	base := language
	if language == .Cpp {
		base = .C
	}
	if language == .TypeScript {
		base = .JavaScript
	}
	if base != language {
		add(&words, CODE_KEYWORDS[base], .Keyword)
		add(&words, CODE_TYPES[base], .Type)
	}
	add(&words, CODE_KEYWORDS[language], .Keyword)
	add(&words, CODE_TYPES[language], .Type)
	#partial switch language {
	case .Python:
		add(&words, "True False None", .Number)
	case .Odin:
		add(&words, "or_else in not_in", .Operator)
		fallthrough
	case .Go:
		add(&words, "true false nil", .Number)
	case .JavaScript, .TypeScript:
		add(&words, "true false null undefined", .Number)
	case .Nix, .JSON, .YAML, .SQL, .Java, .VHDL:
		add(&words, "true false null", .Number)
	case .Cpp:
		add(&words, "true false nullptr", .Number)
	case .C, .Rust, .TOML:
		add(&words, "true false", .Number)
	case .Typst:
		add(&words, "true false auto none", .Number)
	case .Shell:
		add(&words, "echo printf read cd source test eval exec unset shift", .Function)
	}
	return words
}

code_word :: proc(
	text: string,
	language: Language,
	start, end: int,
	words: map[string]Syntax,
) -> Syntax {
	word := text[start:end]
	after := strings.trim_left(text[end:], " \t")
	member := start > 0 && text[start - 1] == '.'
	if language == .TOML || language == .Nix {
		if strings.has_prefix(after, "=") && !strings.has_prefix(after, "==") {
			return .Member
		}
	}
	if language == .YAML && strings.has_prefix(after, ":") {
		return .Member
	}
	if language == .SQL || language == .VHDL {
		word = strings.to_lower(word, context.temp_allocator)
	}
	if style, ok := words[word]; ok {
		return style
	}
	if language == .Odin && strings.has_prefix(after, "::") {
		value := strings.trim_left(after[2:], " \t")
		if strings.has_prefix(value, "proc") {
			return .Function
		}
	}
	if strings.has_prefix(after, "(") || language == .Rust && strings.has_prefix(after, "!") {
		return .Function
	}
	if member {
		return .Member
	}
	if (language in
		   bit_set[Language]{.Odin, .Cpp, .Rust, .Go, .Java, .Python, .TypeScript, .JavaScript}) &&
	   word[0] >= 'A' &&
	   word[0] <= 'Z' {
		return .Type
	}
	return .Plain
}

code_digit :: proc(value: byte) -> bool {
	return value >= '0' && value <= '9'
}

code_letter :: proc(value: byte) -> bool {
	if value == '_' || value >= 128 {
		return true
	}
	return value >= 'a' && value <= 'z' || value >= 'A' && value <= 'Z'
}

code_identifier_end :: proc(text: string, language: Language, start: int) -> int {
	end := start
	for end < len(text) {
		value := text[end]
		if !code_letter(value) &&
		   !code_digit(value) &&
		   !(language in bit_set[Language]{.Nix, .YAML, .TOML} && value == '-') &&
		   !(language == .Nix && value == '\'') {
			break
		}
		end += 1
	}
	return end
}

code_number_end :: proc(text: string, start: int) -> int {
	end := start + 1
	for end < len(text) {
		value := text[end]
		if code_digit(value) || code_letter(value) {
			end += 1
		} else if value == '.' && end + 1 < len(text) && code_digit(text[end + 1]) {
			end += 1
		} else if (value == '+' || value == '-') &&
		   (text[end - 1] == 'e' || text[end - 1] == 'E') {
			end += 1
		} else {
			break
		}
	}
	return end
}

block_comment_end :: proc(text: string, start: int, nested: bool) -> int {
	depth := 1
	for at := start + 2; at + 1 < len(text); at += 1 {
		if text[at:at + 2] == "*/" {
			depth -= 1
			if depth == 0 {
				return at + 2
			}
			at += 1
		} else if nested && text[at:at + 2] == "/*" {
			depth += 1
			at += 1
		}
	}
	return len(text)
}

code_comment_end :: proc(text: string, start: int, language: Language) -> int {
	suffix := text[start:]
	hash := language in bit_set[Language]{.Nix, .Python, .Shell, .TOML, .YAML}
	dash := language == .VHDL || language == .SQL
	// A hash inside a shell word (including $#) or a YAML URL is literal.
	if start > 0 &&
	   (language == .Shell || language == .YAML) &&
	   strings.index_byte(" \t\n;|&()", text[start - 1]) < 0 {
		return start
	}
	if hash && text[start] == '#' ||
	   dash && strings.has_prefix(suffix, "--") ||
	   !hash && !dash && strings.has_prefix(suffix, "//") {
		if newline := strings.index_byte(suffix, '\n'); newline >= 0 {
			return start + newline
		}
		return len(text)
	}
	if (!hash || language == .Nix) && strings.has_prefix(suffix, "/*") {
		return block_comment_end(text, start, language == .Odin || language == .Rust)
	}
	return start
}

code_delimiter :: proc(suffix: string, language: Language) -> string {
	quote := suffix[0]
	if quote == '`' {
		if (language in bit_set[Language]{.Odin, .Go, .JavaScript, .TypeScript, .Shell}) {
			return "`"
		}
		return ""
	}
	if quote == '\'' {
		if language == .Nix {
			return strings.has_prefix(suffix, "''") ? "''" : ""
		}
		if language == .Typst {
			return ""
		}
		// Rust lifetimes and VHDL attributes also start with an apostrophe.
		if (language == .Rust || language == .VHDL) &&
		   len(suffix) > 1 &&
		   code_letter(suffix[1]) &&
		   (len(suffix) < 3 || suffix[2] != '\'') {
			return ""
		}
	}
	if (language == .Python || language == .TOML || language == .Java) &&
	   len(suffix) >= 3 &&
	   suffix[1] == quote &&
	   suffix[2] == quote {
		return suffix[:3]
	}
	return suffix[:1]
}

code_string :: proc(
	text: string,
	start: int,
	delimiter: string,
	language: Language,
	colors: []Syntax,
) -> int {
	quote := delimiter[0]
	raw :=
		quote == '`' && (language == .Go || language == .Odin) ||
		quote == '\'' && (language == .Shell || language == .TOML || language == .Nix) ||
		language == .SQL ||
		language == .VHDL
	multiline :=
		len(delimiter) > 1 ||
		quote == '`' ||
		language == .Shell ||
		language == .SQL ||
		language == .Nix
	end := start + len(delimiter)
	for end < len(text) {
		if text[end] == '\n' && !multiline {
			break
		}
		if strings.has_prefix(text[end:], delimiter) {
			end += len(delimiter)
			break
		}
		if !raw && text[end] == '\\' && end + 1 < len(text) {
			colors[end] = .Escape
			end += 1
			colors[end] = .Escape
			end += 1
			for end < len(text) && text[end] & 0xc0 == 0x80 {
				colors[end] = .Escape
				end += 1
			}
			continue
		}
		end += 1
	}
	style: Syntax = .String
	if (language == .JSON || language == .YAML) &&
	   strings.has_prefix(strings.trim_left(text[end:], " \t"), ":") {
		style = .Member
	}
	for &color in colors[start:end] {
		if color != .Escape {
			color = style
		}
	}
	return end
}

code_token :: proc(
	text: string,
	start: int,
	language: Language,
	words: map[string]Syntax,
) -> (
	int,
	Syntax,
) {
	value := text[start]
	if value == '#' || value == '/' || value == '-' {
		if end := code_comment_end(text, start, language); end > start {
			return end, .Comment
		}
	}
	if value == '#' && (language == .C || language == .Cpp || language == .Odin) ||
	   value == '@' && (language == .Python || language == .Java || language == .Odin) {
		return code_identifier_end(text, language, start + 1), .Directive
	}
	if language == .Odin && start + 1 < len(text) {
		switch text[start:start + 2] {
		case ":=", "..":
			return start + 2, .Operator
		case "->":
			return start + 2, .Punctuation
		}
	}
	if code_digit(value) {
		return code_number_end(text, start), .Number
	}
	if code_letter(value) {
		end := code_identifier_end(text, language, start)
		return end, code_word(text, language, start, end, words)
	}
	if strings.index_byte("+-*/%&|^~!=<>?$#", value) >= 0 {
		return start + 1, .Operator
	}
	if strings.index_byte(",;.:", value) >= 0 {
		return start + 1, .Punctuation
	}
	return start + 1, .Plain
}

// Scan a whole file or a single fenced body at once, so line wrapping and
// scrolling cannot reset an open comment or string. Offsets are source bytes.
highlight_code :: proc(text: string, language: Language) -> []Syntax {
	colors := make([]Syntax, len(text))
	if language == .Unknown || len(text) == 0 {
		return colors
	}
	words := code_words(language)
	defer delete(words)
	lex_code(text, 0, language, words, colors)
	return colors
}

// Color text from start, which must lie between tokens. Note the line starts
// that lie between tokens as well.
lex_code :: proc(
	text: string,
	start: int,
	language: Language,
	words: map[string]Syntax,
	colors: []Syntax,
	resumable: ^[dynamic]int = nil,
) {
	for start := start; start < len(text); {
		if resumable != nil && (start == 0 || text[start - 1] == '\n') {
			if len(resumable) == 0 || resumable[len(resumable) - 1] < start {
				append(resumable, start)
			}
		}
		if text[start] == '"' || text[start] == '\'' || text[start] == '`' {
			if delimiter := code_delimiter(text[start:], language); delimiter != "" {
				start = code_string(text, start, delimiter, language, colors)
				continue
			}
		}
		end, style := code_token(text, start, language, words)
		for &color in colors[start:end] {
			color = style
		}
		start = end
	}
}
