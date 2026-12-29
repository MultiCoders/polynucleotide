package main

// Everforest Dark Medium from Helix (CptPotato and basbebe, based on
// sainnhe's Everforest). Like the local Helix override, leave the document
// background at the terminal default so Monstar retains its transparency.
RESET :: "\x1b[0m"
FG :: "\x1b[38;2;211;198;170m"
RED :: "\x1b[38;2;230;126;128m"
ORANGE :: "\x1b[38;2;230;152;117m"
YELLOW :: "\x1b[38;2;219;188;127m"
GREEN :: "\x1b[38;2;167;192;128m"
AQUA :: "\x1b[38;2;131;192;146m"
BLUE :: "\x1b[38;2;127;187;179m"
PURPLE :: "\x1b[38;2;214;153;182m"
GREY1 :: "\x1b[38;2;133;146;137m"
GREY2 :: "\x1b[38;2;157;169;160m"
BG0 :: "\x1b[38;2;45;53;59m"

BG_POPUP :: "\x1b[48;2;61;72;77m"
BG_STATUS :: "\x1b[48;2;71;82;88m"
BG_SELECTED :: "\x1b[48;2;167;192;128m"
BG_INSERT :: "\x1b[48;2;211;198;170m"
BG_SELECT :: "\x1b[48;2;127;187;179m"
BG_REMOVED :: "\x1b[48;2;81;64;69m"
BG_ADDED :: "\x1b[48;2;66;80;71m"

@(private, rodata)
FOREGROUND := [Syntax]string {
	.Plain       = FG,
	.Keyword     = RED,
	.Operator    = ORANGE,
	.Type        = YELLOW,
	.Number      = PURPLE,
	.String      = AQUA,
	.Comment     = GREY1,
	.Function    = GREEN,
	.Directive   = PURPLE,
	.Member      = BLUE,
	.Punctuation = GREY1,
	.Escape      = GREEN,
	.Heading1    = RED,
	.Heading2    = ORANGE,
	.Heading3    = YELLOW,
	.Heading4    = GREEN,
	.Heading5    = BLUE,
	.Heading6    = PURPLE,
	.List        = RED,
	.Checked     = GREEN,
	.Link        = PURPLE,
	.URL         = BLUE,
	.Inline_Code = GREEN,
	.Block_Code  = AQUA,
}
