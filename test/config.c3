module config_test;

import c3fmt;
import std::io;

<* Compare every field of two configs, so new options are covered automatically. *>
macro bool config_eq(Config a, Config b) => member_eq(a, b);

fn void inline_style_matches_file() @test
{
	Config from_file = c3fmt::parse_from_file("test/config/all.c3fmt")!!;
	Config from_style = c3fmt::parse_inline_style(
		"{use_tabs: false, tab_size: 2, indent_width: 3, max_blank_line_between_statements: 0, "
			"max_line_length: 60, brace_style: C_K&R, else_on_newline: false, newline_at_eof: true, "
			"spaces_before_trailing_comment: 4, align_assignments: false, align_comments: false, "
			"align_case_bodies: false, align_string_concat: true}"
	)!!;

	assert(!config_eq(from_file, c3fmt::default_config()), "fixture should differ from the defaults");
	assert(config_eq(from_style, from_file));
}

fn void inline_style_overrides_only_given_keys() @test
{
	Config conf = c3fmt::parse_inline_style("{indent_width: 2, use_tabs: false}")!!;

	Config expected = c3fmt::default_config();
	expected.indent_width = 2;
	expected.use_tabs = false;
	assert(config_eq(conf, expected));
}

fn void inline_style_empty_is_default() @test
{
	assert(config_eq(c3fmt::parse_inline_style("{}")!!, c3fmt::default_config()));
	assert(config_eq(c3fmt::parse_inline_style("  { , }  ")!!, c3fmt::default_config()));
}

fn void inline_style_whitespace() @test
{
	Config conf = c3fmt::parse_inline_style("{  indent_width :  2 ,max_line_length:80,  }")!!;
	assert(conf.indent_width == 2);
	assert(conf.max_line_length == 80);
}

fn void inline_style_brace_styles() @test
{
	assert(c3fmt::parse_inline_style("{brace_style: ALLMAN}")!!.brace_style == ALLMAN);
	assert(c3fmt::parse_inline_style("{brace_style: K&R}")!!.brace_style == K_AND_R);
	assert(c3fmt::parse_inline_style("{brace_style: C_K&R}")!!.brace_style == C_KR);
	assert(c3fmt::parse_inline_style("{brace_style: LINUX}")!!.brace_style == C_KR);
}

fn void inline_style_knr_order() @test
{
	// K&R turns else_on_newline off, so a later else_on_newline wins, an earlier one doesn't.
	assert(!c3fmt::parse_inline_style("{else_on_newline: true, brace_style: K&R}")!!.else_on_newline);
	assert(c3fmt::parse_inline_style("{brace_style: K&R, else_on_newline: true}")!!.else_on_newline);
}

fn void inline_style_invalid() @test
{
	String[] invalid = {
		"",
		"indent_width: 2", // no braces
		"{indent_width: 2", // missing }
		"{indent_width: 2,", // missing }, rest still valid
		"indent_width: 2}", // missing {
		"{nope: 1}", // unknown key
		"{use_tabs: yes}", // bad bool
		"{tab_size: x}", // bad number
		"{brace_style: K_AND_R}", // bad brace style
		"{indent_width 2}", // missing colon
		"{a: b: c}", // extra colon
	};
	foreach (style : invalid)
	{
		if (try c3fmt::parse_inline_style(style))
		{
			io::eprintfn("Style should be rejected: '%s'", style);
			assert(false);
		}
	}
}

fn void repo_config_is_default() @test
{
	// The README points to .c3fmt as the default configuration.
	assert(config_eq(c3fmt::parse_from_file(".c3fmt")!!, c3fmt::default_config()));
}