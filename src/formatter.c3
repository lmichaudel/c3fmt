module c3fmt;

import ts;
import tree_sitter_c3;

import c3fmt::printer;
import c3fmt::token;
import std::collections::list;
// c3fmt off
alias StringList = list::List {String};

struct C3Fmt
{
	Config config;
	String source_code;

	bool wrapping_enabled;
	bool formatter_enabled;

	usz next_group_id;

	TSParser* parser;
	TokenBuffer buf;
	DString dstr_buf;
	uint indent_level;

	usz disabled_start_byte;
	sz disabled_start_buf_len;

	// Column the next one-line case body aligns to (0 = none), see case_align_col.
	usz pending_case_align;
}

fn C3Fmt? new(String source_code, Config config)
{
	C3Fmt instance;

	instance.source_code = source_code.copy(mem);
	instance.config = config;
	instance.wrapping_enabled = true;
	instance.formatter_enabled = true;
	instance.parser = ts::parser::new_with_language(tree_sitter_c3::language())!;
	instance.buf.init(mem);
	instance.dstr_buf.init(mem);
	instance.indent_level = 0;
	instance.disabled_start_byte = 0;
	instance.disabled_start_buf_len = 0;

	return instance;
}

fn void C3Fmt.free(&self)
{
	ts::parser_delete(self.parser);
	self.source_code.free(mem);
	self.buf.free();
	self.dstr_buf.free();
}

// Wrap priorities: higher priority wraps earlier (preferred break points).
// Method chains have highest priority so chained calls break before their arguments.
// Lists, arguments, parameters, initializers, faultdefs, and ternaries break next.
// Binary operators break after lists.
const usz WRAP_PRIO_LOWEST        = 0;
const usz WRAP_PRIO_BINARY_EXPR   = 1;
const usz WRAP_PRIO_CALL_ARG      = 2;
const usz WRAP_PRIO_INITIALIZER   = 2;
const usz WRAP_PRIO_PARAM_LIST    = 2;
const usz WRAP_PRIO_FAULTDEF      = 2;
const usz WRAP_PRIO_CONCAT_STRING = 2;
const usz WRAP_PRIO_COND_EXPR     = 2;
const usz WRAP_PRIO_METHOD_CHAIN  = 3;

fn usz C3Fmt.begin_wrap_group(&self, usz priority, bool force_wrap = false)
{
	self.next_group_id++;
	self.buf.push(token::begin_wrap_group(self.next_group_id, priority, force_wrap));
	return self.next_group_id;
}

fn void C3Fmt.indent(&self)
{
	self.indent_level++;
	self.buf.push(token::indent());
}

fn void C3Fmt.dedent(&self)
{
	if (self.indent_level > 0)
	{
		self.indent_level--;
		self.buf.push(token::dedent());
	}
}

fn Token? C3Fmt.pop_token(&self)
{
	Token? tok = self.buf.pop();
	if (try t = tok)
	{
		if (t.kind == TokenKind.INDENT)
		{
			self.indent_level--;
		}
		else if (t.kind == TokenKind.DEDENT)
		{
			self.indent_level++;
		}
	}
	return tok;
}

fn usz C3Fmt.current_column(&self)
{
	usz col = (usz)self.indent_level * (self.config.use_tabs ? self.config.tab_size : self.config.indent_width);

	// Scan backwards for current line tokens
	int i = (int)self.buf.len() - 1;
	while (i >= 0 && self.buf[i].kind != NEWLINE)
	{
		if (self.buf[i].kind == ALIGN)
		{
			if (self.buf[i].align_col > col)
			{
				col = self.buf[i].align_col;
			}
		}
		else
		{
			col += self.buf[i].len();
		}
		i--;
	}
	return col;
}

fn void C3Fmt.check_directive(&self, String comment, TSNode node)
{
	String text = comment.trim();
	if (text.starts_with("//"))
	{
		text = text[2..].trim();
	}
	else if (text.starts_with("/*"))
	{
		text = text[2 : text.len >= 4 ? text.len - 4 : 0].trim();
	}
	if (text.starts_with("c3fmt on") && !self.formatter_enabled)
	{
		// must keep indent/dedent tokens
		TokenBuffer structural_tokens;
		structural_tokens.init(mem);
		defer structural_tokens.free();

		for (sz i = self.disabled_start_buf_len; i < self.buf.len(); i++)
		{
			Token tok = self.buf[i];
			if (tok.kind == TokenKind.INDENT || tok.kind == TokenKind.DEDENT)
			{
				structural_tokens.push(tok);
			}
		}

		while (self.buf.len() > self.disabled_start_buf_len)
		{
			(void)self.buf.pop();
		}

		usz start = self.disabled_start_byte;
		usz end = node.start_byte();
		if (start <= end && end <= self.source_code.len)
		{
			String raw_text = self.source_code[start : end - start];

			// Trim spaces and tabs from the end to remove manual indentation before the directive
			int trim_len = 0;
			for (int j = (int)raw_text.len - 1; j >= 0; j--)
			{
				char c = raw_text[j];
				if (c == ' ' || c == '\t')
				{
					trim_len++;
				}
				else
				{
					break;
				}
			}
			raw_text = raw_text[0 : raw_text.len - trim_len];

			// Strip exactly one trailing newline, as self.buf.newline() will insert one right after
			if (raw_text.ends_with("\r\n"))
			{
				raw_text = raw_text[0 : raw_text.len - 2];
			}
			else if (raw_text.ends_with("\n"))
			{
				raw_text = raw_text[0 : raw_text.len - 1];
			}

			if (raw_text != "") self.buf.text(raw_text);

			self.buf.newline();
			foreach (tok : structural_tokens)
			{
				self.buf.push(tok);
			}
		}

		self.formatter_enabled = true;
	}
}

fn void C3Fmt.check_directive_after(&self, String comment, TSNode node)
{
	String text = comment.trim();
	if (text.starts_with("//"))
	{
		text = text[2..].trim();
	}
	else if (text.starts_with("/*"))
	{
		text = text[2 : text.len >= 4 ? text.len - 4 : 0].trim();
	}
	if (text.starts_with("c3fmt off") && self.formatter_enabled)
	{
		self.formatter_enabled = false;
		self.disabled_start_byte = node.end_byte();
		self.disabled_start_buf_len = self.buf.len();
	}
}

faultdef SOURCE_CODE_CONTAINS_ERROR;
faultdef CODE_SEMANTIC_MISMATCH;

fn void? C3Fmt.format(&self, bool check = false)
{
	ts::parser_reset(self.parser);

	TSTree* tree = ts::parser::parse_string(self.parser, null, self.source_code);
	defer ts::tree_delete(tree);

	TSNode root = ts::tree_root_node(tree);
	if (ts::node_has_error(root))
	{
		return SOURCE_CODE_CONTAINS_ERROR~;
	}

	self.process_node(root);
	// if c3fmt off was forgotten
	if (!self.formatter_enabled)
	{
		TokenBuffer structural_tokens;
		structural_tokens.init(mem);
		defer structural_tokens.free();

		for (sz i = self.disabled_start_buf_len; i < self.buf.len(); i++)
		{
			Token tok = self.buf[i];
			if (tok.kind == TokenKind.INDENT || tok.kind == TokenKind.DEDENT)
			{
				structural_tokens.push(tok);
			}
		}

		while (self.buf.len() > self.disabled_start_buf_len)
		{
			(void)self.buf.pop();
		}

		usz start = self.disabled_start_byte;
		usz end = root.end_byte();
		if (start <= end && end <= self.source_code.len)
		{
			String raw_text = self.source_code[start : end - start];

			raw_text = raw_text.trim_right();
			if (raw_text != "") self.buf.text(raw_text);

			self.buf.newline();
			foreach (tok : structural_tokens)
			{
				self.buf.push(tok);
			}
		}
		self.formatter_enabled = true;
	}

	self.buf.eof();

	self.print();

	if (check)
	{
		ts::parser_reset(self.parser);
		TSTree* f_tree = ts::parser::parse_string(
			self.parser,
			null,
			self.dstr_buf.str_view()
		);
		defer ts::tree_delete(f_tree);

		TSNode f_root = ts::tree_root_node(f_tree);

		if (!ts::same_semantic(root, f_root))
		{
			return CODE_SEMANTIC_MISMATCH~;
		}
	}
}

module c3fmt @private;

import std::io;
import ts;

<*
 Reattach a comment node to the previous statement when it appears immediately
 after it (blank_line_amount == 0, trailing) or one line below a scope-exit
 token (blank_line_amount == 1, restick).

 Returns true if the comment was reattached and the caller's loop should
 continue to the next child.

 @param child            : "The comment node to reattach."
 @param blank_line_amount : "Blank lines between the previous sibling and this node."
 @param with_repair_indent : "When true, first pop() the last token and handle the case where it is an INDENT token (compound/asm variant). When false, simply gobble the last newline (uncanny-scope variant)."
*>
fn bool C3Fmt.reattach_comment(&self, TSNode child, int blank_line_amount, bool with_repair_indent = true)
{
	if (!(blank_line_amount == 0 || blank_line_amount == 1)) return false;
	if (!child.is_comment()) return false;

	bool popped_indent = false;
	if (try last = self.buf.last())
	{
		if (last.kind == TokenKind.DEDENT)
		{
			(void)self.pop_token();
			popped_indent = true;
		}
	}

	if (blank_line_amount == 0) // trailing
	{
		if (with_repair_indent)
		{
			bool repair_indent = false;
			if (self.buf.len() == 0)
			{
				if (popped_indent) self.dedent();
				return false;
			}
			Token tok = self.pop_token()!!;

			if (tok.kind == TokenKind.INDENT)
			{
				if (!self.buf.gobble_last_newline())
				{
					self.buf.push(tok);
					self.indent_level++;
					if (popped_indent) self.dedent();
					return false;
				}
				repair_indent = true;
			}
			else if (tok.kind == TokenKind.NEWLINE)
			{
				// fine
			}
			else
			{
				self.buf.push(tok);
				if (popped_indent) self.dedent();
				return false;
			}

			for (uint k = 0; k < self.config.spaces_before_trailing_comment; ++k) {
				self.buf.space();
			}

			self.process_comment(child, is_trailing: true);
			self.buf.newline();

			if (repair_indent)
			{
				self.indent();
			}
		}
		else
		{
			if (self.buf.len() == 0 || !self.buf.gobble_last_newline())
			{
				if (popped_indent) self.dedent();
				return false;
			}

			for (uint k = 0; k < self.config.spaces_before_trailing_comment; ++k) {
				self.buf.space();
			}

			self.process_comment(child, is_trailing: true);
			self.buf.newline();
		}

		if (popped_indent)
		{
			self.dedent();
		}
		return true;
	}

	if (blank_line_amount == 1
		&& popped_indent) // restick to previous uncanny stmt
	{
		self.process_comment(child, is_trailing: true);
		self.buf.newline();
		self.dedent();
		return true;
	}

	return false;
}

fn void C3Fmt.open_brace(&self, bool force_newline = false)
{
	if ((self.config.brace_style == K_AND_R || self.config.brace_style == C_KR) && !force_newline)
	{
		if (self.buf.gobble_last_newline())
		{
			self.buf.space();
		}
		else
		{
			Token? last = self.buf.last();
			if (try l = last)
			{
				if (l.kind != TokenKind.SPACE)
				{
					self.buf.space();
				}
			}
			else
			{
				self.buf.space();
			}
		}
	}
	else
	{
		self.buf.newline();
	}

	self.buf.text("{");
	self.buf.newline();
	self.indent();
}

fn void C3Fmt.close_brace(&self)
{
	self.dedent();
	self.buf.text("}");
}

faultdef NOT_FOUND;

<* `faultdef`, `excuse` and `faultset` all introduce a faultdef_declaration. *>
fn bool is_fault_keyword(String type)
{
	return type == "faultdef" || type == "excuse" || type == "faultset";
}

fn bool C3Fmt.has_trailing_comma(&self, TSNode node)
{
	TSNode parent = ts::node_parent(node);
	if (ts::node_is_null(parent)) return false;

	bool start_searching = false;
	for (uint i = 0; i < ts::node_child_count(parent); ++i)
	{
		TSNode child = ts::node_child(parent, i);
		if (ts::node_eq(child, node))
		{
			start_searching = true;
			continue;
		}
		if (start_searching)
		{
			if (child.type() == ",") return true;
			if (ts::node_is_named(child) || child.type() == "}" || child.type() == "{") return false;
		}
	}
	return false;
}

fn bool is_declaration_wrapper(TSNode node)
{
	String type = node.type();
	return type == "declaration_stmt" || type == "global_declaration";
}

fn TSNode declaration_target(TSNode node)
{
	if (!is_declaration_wrapper(node)) return node;

	for (uint i = 0; i < ts::node_named_child_count(node); ++i)
	{
		TSNode child = ts::node_named_child(node, i);
		if (child.type() == "doc_comment" || child.is_comment()) continue;
		return child;
	}
	return (TSNode){};
}

fn TSNode unwrap_rethrow(TSNode node)
{
	while (!ts::node_is_null(node) && node.type() == "rethrow_expr")
	{
		node = ts::node_named_child(node, 0);
	}
	return node;
}

fn void C3Fmt.process_declaration_prefix(&self, TSNode node, TSNode target)
{
	if (!is_declaration_wrapper(node)) return;

	for (uint i = 0; i < ts::node_child_count(node); ++i)
	{
		TSNode child = ts::node_child(node, i);
		if (ts::node_eq(child, target)) return;
		if (ts::node_is_named(child)) self.process_node(child);
	}
}

fn bool is_alignable_block_node(TSNode node)
{
	node = declaration_target(node);
	if (ts::node_is_null(node)) return false;
	String type = node.type();
	if (type == "const_declaration" || type == "var_declaration" || type == "enum_constant") return true;
	if (type != "declaration") return false;
	if (node.start_point_row() == node.end_point_row()) return true;
	if (!node.has_child_with_field("right")) return false;
	String right_type = node.get_child_with_field("right").type();
	return right_type == "binary_expr" || right_type == "ternary_expr" || right_type == "elvis_orelse_expr";
}

fn TSNode find_assignment_op(TSNode node)
{
	TSNode target = declaration_target(node);
	if (ts::node_is_null(target)) return (TSNode){};
	String type = target.type();

	for (uint i = 0; i < ts::node_child_count(target); ++i)
	{
		TSNode c = ts::node_child(target, i);
		String t = c.type();
		if (t == "=" || t == "=>") return c;
		if ((t == "initializer_list" || t == "enum_arg") && type == "enum_constant") return c;
		if (t == "macro_func_body")
		{
			if (c.has_child_of_type("implies_body")) return c;
		}
	}
	return (TSNode){};
}

fn void C3Fmt.process_assignment_left(&self, TSNode target, TSNode op)
{
	bool first = true;
	for (uint k = 0; k < ts::node_child_count(target); ++k) {
		TSNode c = ts::node_child(target, k);
		if (ts::node_eq(c, op)) break;
		if (ts::node_is_named(c)) {
			if (!first && c.type() != "macro_param_list") self.buf.push(token::space());
			self.process_node(c);
			first = false;
		} else {
			String t = c.get_text(self.source_code);
			if (t == "const" || t == "var" || t == "static" || t == "pub" || t == "macro") {
				if (!first) self.buf.push(token::space());
				self.buf.push(token::text(t));
				first = false;
			}
		}
	}
}

fn void C3Fmt.process_alignment_probe_node(&self, TSNode child)
{
	if (child.type() == "declaration_stmt" || child.type() == "global_declaration")
	{
		self.process_composite(child, append_newline: false);
		return;
	}

	self.process_node(child, false);
}

fn void C3Fmt.process_aligned_block(&self, TSNode parent, uint start_index, uint end_index)
{
	usz max_op_col = 0;
	usz max_comment_col = 0;

	uint named_child_count = ts::node_named_child_count(parent);

	// dry run to find columns
	for (uint i = start_index; i < end_index; ++i)
	{
		TSNode child = ts::node_named_child(parent, i);
		if (child.is_comment()) continue;

		sz start_buf_len = self.buf.len();

		TSNode op = find_assignment_op(child);
		if (!ts::node_is_null(op))
		{
			// Format up to the '='
			TSNode target = declaration_target(child);
			self.process_assignment_left(target, op);
			max_op_col = max(max_op_col, self.current_column());
		}

		// Reset and format whole node without trailing newline to find comment col
		while (self.buf.len() > start_buf_len) (void)self.pop_token();

		self.process_alignment_probe_node(child);

		if (i + 1 < named_child_count)
		{
			TSNode next = ts::node_named_child(parent, i + 1);
			if (next.start_point_row() == child.end_point_row() && next.is_comment())
			{
				max_comment_col = max(max_comment_col, self.current_column());
			}
		}

		while (self.buf.len() > start_buf_len) {
			(void)self.pop_token();
		}
	}

	if (self.config.max_line_length > 0 && max_op_col > 0)
	{
		for (uint i = start_index; i < end_index; ++i)
		{
			TSNode child = ts::node_named_child(parent, i);
			if (child.is_comment()) continue;

			sz start_buf_len = self.buf.len();
			TSNode op = find_assignment_op(child);
			if (ts::node_is_null(op)) continue;

			TSNode target = declaration_target(child);
			TSNode right = (target.type() == "macro_declaration" || !target.has_child_with_field("right"))
				? (TSNode){}
				: target.get_child_with_field("right");
			right = unwrap_rethrow(right);

			if (ts::node_is_null(right) || right.type() != "call_expr") continue;

			self.process_assignment_left(target, op);
			usz op_col = self.current_column();
			while (self.buf.len() > start_buf_len) (void)self.pop_token();

			self.process_alignment_probe_node(child);
			usz line_col = self.current_column();
			while (self.buf.len() > start_buf_len) (void)self.pop_token();

			if (max_op_col > op_col
				&& line_col <= self.config.max_line_length
				&& line_col + (max_op_col - op_col) > self.config.max_line_length)
			{
				max_op_col = 0;
				break;
			}
		}
	}

	if (max_op_col > 80) {
		max_op_col = 0;
	}


	// Final pass
	uint i = start_index;
	bool align_consecutive_comments = false;
	while (i < end_index)
	{
		TSNode child = ts::node_named_child(parent, i);

		int blank_line_amount = 0;
		if (i > start_index)
		{
			TSNode sibling = ts::node_named_child(parent, i - 1);
			blank_line_amount = (int)child.start_point_row() - (int)sibling.end_point_row();
			for (int j = 0; j < blank_line_amount - 1; ++j) self.buf.push(token::newline());
		}

		if (blank_line_amount > 1)
		{
			align_consecutive_comments = false;
		}

		TSNode op = find_assignment_op(child);
		bool is_aligned_standalone_comment = false;

		if (!ts::node_is_null(op) && max_op_col > 0)
		{
			TSNode target = declaration_target(child);
			TSNode right = (target.type() == "macro_declaration" || !target.has_child_with_field("right")) ? (TSNode){} : target.get_child_with_field("right");

			self.process_declaration_prefix(child, target);

			// Format until '='
			self.process_assignment_left(target, op);

			self.buf.push(token::align(max_op_col));
			self.buf.push(token::space());
			if (!ts::node_is_null(right))
			{
				self.buf.push(token::text(op.get_text(self.source_code)));
				self.buf.push(token::space());
			}

			TSNode right_to_use = ts::node_is_null(right) ? op : right;
			// Value alignment logic for math signs
			if (!ts::node_is_null(right_to_use)) {
				String text = right_to_use.get_text(self.source_code);
				bool has_negatives = false;
				for (uint m = start_index; m < end_index; ++m) {
					TSNode decl = ts::node_named_child(parent, m);
					TSNode op2 = find_assignment_op(decl);
					if (!ts::node_is_null(op2)) {
						TSNode t2 = declaration_target(decl);
						TSNode r2 = (t2.type() == "macro_declaration" || !t2.has_child_with_field("right")) ? (TSNode){} : t2.get_child_with_field("right");
						// For macros, the 'right' side is the body, but it starts with =>
						if (ts::node_is_null(r2) && t2.type() == "macro_declaration") r2 = op2;
						if (!ts::node_is_null(r2) && r2.get_text(self.source_code).starts_with("-")) {
							has_negatives = true;
							break;
						}
					}
				}
				if (has_negatives && !text.starts_with("-")) {
					self.buf.push(token::space());
				}
				self.process_node(right_to_use);
			}

			// Format rest (normally just ';')
			bool found_op = false;
			for (uint k = 0; k < ts::node_child_count(target); ++k) {
				TSNode c = ts::node_child(target, k);
				if (!found_op) {
					if (ts::node_eq(c, op)) found_op = true;
					continue;
				}
				if (ts::node_eq(c, right)) continue;
				if (ts::node_is_named(c)) {
					if (c.is_comment()) {
						self.buf.push(token::space());
						self.buf.push(token::text(c.get_text(self.source_code)));
					} else {
						self.process_node(c, false);
					}
				} else {
					self.buf.push(token::text(c.get_text(self.source_code)));
				}
			}

			// Semicolon of declaration_stmt if any
			if (is_declaration_wrapper(child)) {
				bool found_target = false;
				for (uint s = 0; s < ts::node_child_count(child); ++s) {
					TSNode sc = ts::node_child(child, s);
					if (!found_target) {
						if (ts::node_eq(sc, target)) found_target = true;
						continue;
					}
					if (ts::node_is_named(sc)) {
						if (sc.is_comment()) {
							self.buf.push(token::space());
							self.buf.push(token::text(sc.get_text(self.source_code)));
						} else {
							self.process_node(sc, false);
						}
					} else {
						self.buf.push(token::text(sc.get_text(self.source_code)));
					}
				}
			}

			if (self.has_trailing_comma(child))
			{
				self.buf.text(",");
			}

			align_consecutive_comments = false;
		}
		else if (child.is_comment() && max_comment_col > 0 && self.config.align_comments && align_consecutive_comments)
		{
			self.buf.push(token::align(max_comment_col));
			for (uint k = 0; k < self.config.spaces_before_trailing_comment; ++k)
			{
				self.buf.space();
			}
			self.process_comment(child, is_trailing: true);
			self.buf.push(token::newline());
			is_aligned_standalone_comment = true;
		}
		else
		{
			self.process_node(child, false);
			align_consecutive_comments = false;
		}

		// Handle trailing comment alignment
		if (i + 1 < named_child_count && !is_aligned_standalone_comment)
		{
			TSNode next = ts::node_named_child(parent, i + 1);
			if (next.start_point_row() == child.end_point_row() && next.is_comment())
			{
				if (self.config.align_comments)
				{
					self.buf.push(token::align(max_comment_col));
				}
				for (uint k = 0; k < self.config.spaces_before_trailing_comment; ++k) self.buf.space();
				self.process_comment(next, is_trailing: true);
				i++; // Skip comment in next iteration
				align_consecutive_comments = true;
			}
		}

		if (child.is_comment())
		{
			self.buf.gobble_last_newline();
		}

		self.buf.push(token::newline());
		i++;
	}
}


<*
 Format a compound block" like node. Open and close with a specified string (that can contain line return(s)).
 Will then format each subchild. If a child is a "statement" it's its role to append a newline.
 This function will also preserve original blank lines between statements form source code. (can be capped)
 This function will preserve same line comments.
 @param node : "The processed node"
*>
fn void C3Fmt.process_compound(&self, TSNode node)
{
	uint named_child_count = ts::node_named_child_count(node);
	for (uint i = 0; i < named_child_count; ++i)
	{
		TSNode child = ts::node_named_child(node, i);

		int blank_line_amount = 0;
		if (i > 0)
		{
			TSNode sibling = ts::node_named_child(node, i - 1);
			blank_line_amount = (int)child.start_point_row()
				- (int)sibling.end_point_row();
		}
		blank_line_amount = min(
			blank_line_amount,
			(int)self.config.max_blank_line_between_statements + 1
		);

		for (int j = 0; j < blank_line_amount - 1; ++j)
		{
			self.buf.newline();
		}

		// Reattach comment
		if (i > 0 && self.reattach_comment(child, blank_line_amount))
		{
			continue;
		}

		// Alignment logic
		if (self.config.align_assignments && is_alignable_block_node(child))
		{
			uint j = i + 1;
			while (j < named_child_count)
			{
				TSNode next = ts::node_named_child(node, j);
				// If there's a blank line, it breaks the alignment block
				if (next.start_point_row() - ts::node_named_child(node, j - 1).end_point_row() > 1) break;
				if (!is_alignable_block_node(next) && !next.is_comment()) break;
				j++;
			}

			if (j > i + 1)
			{
				self.process_aligned_block(node, i, j);
				i = j - 1;
				continue;
			}
		}

		self.process_node(child, true);
	}
}

faultdef NO_WRAP;
alias AddWrapPointFn = fn WrapPoint?(String type, String field, usz id);
<*
 Format a "line" composed of several nodes.
 Append a white space between each node.

 NOTE: I really like to idea to provide some function argument so special
 note can hook into the logic and add what they want, like it's done for
 wrap_point
 @param node : "The processed node"
 @param skip_space_type : "Do not append a white space before these type"
 @param skip_space_if_after : "Do not append a white space after these type"
 @param append_newline : "If true, will append a newline"
 @param add_wrap_point_fn : "Allow to set wrap point on specific children"
*>
fn void C3Fmt.process_composite(
	&self,
	TSNode node,
	String[] skip_space_type = { ";" },
	String[] skip_space_if_after = { },
	bool append_newline = false,
	AddWrapPointFn add_wrap_point_fn = null,
	usz group_id = 0,
	bool respect_input_newlines = false,
	String[] skip_child_type = {}
)
{
	bool found_inline = false;
	for (uint i = 0; i < ts::node_child_count(node); ++i)
	{
		TSNode child = ts::node_child(node, i);
		String type = child.type();

		if (skip_child_type.contains(type))
		{
			continue;
		}

		String prev_type = i > 0 ? ts::node_child(node, i - 1).type() : "";

		if (i > 0
			&& !(i == 1 && ts::node_child(node, 0).type() == "doc_comment")
			&& !skip_space_type.contains(type)
			&& !skip_space_if_after.contains(prev_type)
			&& !(prev_type.starts_with("$") && (type == "paren_expr" || type == "(")))
		{
			if (respect_input_newlines && child.start_point_row() > ts::node_child(node, i - 1).end_point_row())
			{
				self.buf.newline();
			}
			else
			{
				if (child.type() == "line_comment")
				{
					for (uint k = 0; k < self.config.spaces_before_trailing_comment; ++k) self.buf.space();
				}
				else
				{
					self.buf.space();
				}
			}
		}

		if (add_wrap_point_fn && self.wrapping_enabled)
		{
			WrapPoint? wrap_point = add_wrap_point_fn(
				type,
				child.field_name(),
				group_id
			);
			if (try wrap_point)
			{
				self.buf.wrap_point(wrap_point);
			}
		}

		if (child.is_comment())
		{
			if (child.type() == "block_comment")
			{
				self.process_block_comment(child);
			}
			else if (child.type() == "line_comment")
			{
				String comment_str = child.get_text(self.source_code).trim_right();
				self.check_directive(comment_str, child);
				self.buf.inline_comment(comment_str);
				self.check_directive_after(comment_str, child);
				found_inline = true;
			}
			else if (child.type() == "doc_comment")
			{
				unreachable();
			}
		}
		else
		{
			if (ts::node_is_named(child))
			{
				self.process_node(child);
			}
			else
			{
				String text = child.get_text(self.source_code);
				if (respect_input_newlines && text == "}")
				{
					self.dedent();
				}

				self.buf.text(text);

				if (respect_input_newlines && text == "{")
				{
					self.indent();
				}
			}
		}
	}

	if (append_newline)
	{
		self.buf.newline();
	}
}

<*
 Format a sequence of adjacent string/bytes literals (implicit concatenation).
 Each literal after the first becomes a wrap point, so an over-long concatenation
 is broken with one literal per line, keeping the first on the opening line.
 @param node : "The string_expr or bytes_expr node"
*>
fn void C3Fmt.process_concat_literals(&self, TSNode node)
{
	// Comments between literals are rare; fall back to the plain layout for them.
	for (uint i = 0; i < ts::node_child_count(node); ++i)
	{
		if (ts::node_child(node, i).is_comment())
		{
			self.process_composite(node);
			return;
		}
	}

	if (!self.wrapping_enabled)
	{
		self.process_composite(node);
		return;
	}

	usz id = self.begin_wrap_group(WRAP_PRIO_CONCAT_STRING);

	// When aligning, continuation literals line up under the first literal's
	// column; otherwise they hang one indent level below.
	// The first literal's final column is only known once enclosing wraps (e.g. after a
	// call's `(`) are applied, so mark it with an anchor the printer resolves.
	bool align = self.config.align_string_concat;
	usz align_col = align ? self.current_column() : 0;
	if (align) self.buf.push(token::anchor(id));

	for (uint i = 0; i < ts::node_child_count(node); ++i)
	{
		TSNode child = ts::node_child(node, i);

		if (i > 0)
		{
			self.buf.space();
			self.buf.wrap_point({ .indent = align ? 0 : 1, .group_id = id });
			if (align)
			{
				self.buf.push(token::align_to(id, align_col));
			}
		}

		self.process_node(child);
	}
}

<*
 Rawly format node sequentially, without appending any separator between them.
 Useful for nodes like field accessor ("my_struct.my_field").
 @param node : "The processed node"
*>
fn void C3Fmt.process_sequence(
	&self,
	TSNode node,
	AddWrapPointFn add_wrap_point_fn = null,
	usz group_id = 0
)
{
	for (uint i = 0; i < ts::node_child_count(node); ++i)
	{
		TSNode child = ts::node_child(node, i);

		if (add_wrap_point_fn && self.wrapping_enabled)
		{
			WrapPoint? wrap_point = add_wrap_point_fn(
				child.type(),
				child.field_name(),
				group_id
			);
			if (try wrap_point)
			{
				self.buf.wrap_point(wrap_point);
			}
		}

		if (child.is_comment())
		{
			if (child.type() == "block_comment")
			{
				self.process_block_comment(child);
			}
			else if (child.type() == "line_comment")
			{
				String comment_str = child.get_text(self.source_code).trim_right();
				self.check_directive(comment_str, child);
				self.buf.inline_comment(comment_str);
				self.check_directive_after(comment_str, child);
			}
			else if (child.type() == "doc_comment")
			{
				unreachable();
			}
		}
		else
		{
			if (ts::node_is_named(child))
			{
				self.process_node(child);
			}
			else
			{
				self.buf.text(child.get_text(self.source_code));
			}
		}
	}
}

<*
 A special function for things like case, $if etc...
 @param node : "The processed node"
*>
fn void C3Fmt.process_uncanny_scope(
	&self,
	TSNode node,
	String scope_enter_type = ":",
	String scope_exit_type = ""
)
{
	bool is_single_line = node.start_point_row() == node.end_point_row();
	sz start_idx = self.buf.len();

	// Only meant for this case: clear it so nested switches don't inherit it.
	usz case_align = self.pending_case_align;
	self.pending_case_align = 0;

	bool entered_scope = false;
	uint entered_scope_id;

	for (uint i = 0; i < ts::node_child_count(node); ++i)
	{
		TSNode child = ts::node_child(node, i);

		if (!entered_scope)
		{
			if (i > 0 && child.type() != ":")
			{
				self.buf.space();
			}

			if (child.is_comment())
			{
				assert (child.type() == "block_comment");
				self.process_block_comment(child);
			}
			else
			{
				if (ts::node_is_named(child))
				{
					self.process_node(child);
				}
				else
				{
					self.buf.text(child.get_text(self.source_code));
				}
			}

			if (child.type() == scope_enter_type)
			{
				entered_scope = true;
				entered_scope_id = i;

				// Pads to the aligned column; collapse_single_line then turns the newline into one space.
				if (case_align > 0 && is_single_line) self.buf.push(token::align(case_align));

				// Check for trailing comment
				if (i < ts::node_child_count(node) - 1)
				{
					TSNode next = ts::node_child(node, i + 1);
					if (next.is_comment() && ts::same_line(child, next))
					{
						for (uint k = 0; k < self.config.spaces_before_trailing_comment; ++k) {
							self.buf.space();
						}
						self.process_comment(next, is_trailing: true);
						i++; // advance
					}
				}
				self.buf.newline();
				self.indent();
			}
		}
		else
		{
			int blank_line_amount = 0;
			if (i > entered_scope_id + 1)
			{
				TSNode sibling = ts::node_child(node, i - 1);
				blank_line_amount = (int)child.start_point_row()
					- (int)sibling.end_point_row();
			}
			blank_line_amount = min(
				blank_line_amount,
				(int)self.config.max_blank_line_between_statements + 1
			);

			for (int j = 0; j < blank_line_amount - 1; ++j)
			{
				self.buf.newline();
			}

			// Reattach comment
			if (i > entered_scope_id + 1
				&& self.reattach_comment(child, blank_line_amount, false))
			{
				continue;
			}

			if (child.type() == scope_exit_type)
			{
				assert (!ts::node_is_named(child));
				// The only scope exit i know are $endif $endforeach etc...
				// there are never named so we can just output text
				self.dedent();
				self.buf.text(child.get_text(self.source_code));
				self.buf.newline();

				assert (i == ts::node_child_count(node) - 1);
				if (is_single_line) self.collapse_single_line(start_idx);
				return;
			}

			if (ts::node_is_named(child))
			{
				self.process_node(child, inside_compound: true);
			}
			else
			{
				// a workaround for ';' after compound statements
				if (ts::node_type(child) == ";"
					&& ts::node_type(ts::node_child(node, i - 1))
						== "compound_stmt")
				{
					assert (self.buf.gobble_last_newline());
					self.buf.text(";");
					self.buf.newline();
				}
				else
				{
					self.buf.text(child.get_text(self.source_code));
				}
			}
		}
	}
	self.dedent();
	if (is_single_line) self.collapse_single_line(start_idx);
}

fn void C3Fmt.process_asm_block_stmt(&self, TSNode node)
{
	bool in_scope = false;
	uint in_scope_id;
	for (uint i = 0; i < ts::node_child_count(node); ++i)
	{
		TSNode child = ts::node_child(node, i);
		String type = child.type();

		if (!in_scope)
		{
			String[] skip_space_type = { "(", ")", ";" };
			String[] skip_space_if_after = { "(" };
			if (i > 0 && !skip_space_type.contains(type)
				&& !skip_space_if_after.contains(
					ts::node_child(node, i - 1).type()
				))
			{
				self.buf.space();
			}

			if (child.is_comment())
			{
				if (child.type() == "block_comment")
				{
					self.process_block_comment(child);
				}
				if (child.type() == "line_comment")
				{
					if (i == ts::node_child_count(node) - 1)
					{
						io::eprintfn("Found an inline comment as last child?");
						unreachable();
					}
					String raw = child.get_text(self.source_code).trim_right();
					String directive = raw[2..].trim();
					self.check_directive(directive, child);
					self.buf.inline_comment(raw);
					self.check_directive_after(directive, child);
				}
			}
			else
			{
				if (ts::node_is_named(child))
				{
					self.process_node(child);
				}
				else
				{
					if (type == "{")
					{
						// TODO
						self.open_brace();
						in_scope = true;
						in_scope_id = i;

						continue;
					}
					self.buf.text(child.get_text(self.source_code));
					if (type == ";")
					{
						self.buf.newline();
					}
				}
			}
		}
		else
		{
			if (type == "}")
			{
				self.close_brace();
				self.buf.newline();

				return; // TODO assert we are finished
			}
			int blank_line_amount = 0;
			if (i > in_scope_id)
			{
				TSNode sibling = ts::node_child(node, i - 1);
				blank_line_amount = (int)child.start_point_row()
					- (int)sibling.end_point_row();
			}
			blank_line_amount = min(
				blank_line_amount,
				(int)self.config.max_blank_line_between_statements + 1
			);

			for (int j = 0; j < blank_line_amount - 1; ++j)
			{
				self.buf.newline();
			}

			// Reattach comment
			if (i > in_scope_id && self.reattach_comment(child, blank_line_amount))
			{
				continue;
			}

			self.process_node(child, true);
		}
	}
}

<*
 Extract raw comment (without // or /* */ delimiters).
 @param comment : "The processed node"
*>
fn String C3Fmt.extract_comment_string(&self, TSNode comment)
{
	assert (comment.is_comment());
	if (comment.type() == "line_comment")
	{
		String text = comment.get_text(self.source_code);
		text = text[2..]; // trim // or #!

		return text.trim();
	}
	else if (comment.type() == "block_comment")
	{
		String text = ts::node_named_child(
			comment,
			0
		).get_text(self.source_code);

		return text.trim();
	}
	unreachable();
}

<*
 Pretty print a comment.
 @param node : "The processed node"
*>
fn void C3Fmt.process_comment(&self, TSNode node, bool is_trailing = false)
{
	assert (node.is_comment());

	if (node.type() == "block_comment")
	{
		self.process_block_comment(node);
	}
	if (node.type() == "line_comment")
	{
		self.process_line_comment(node, is_trailing);
	}
}

<*
 Pretty print a block comment.
 @param node : "The processed node"
*>
fn void C3Fmt.process_block_comment(&self, TSNode node)
{
	String raw = node.get_text(self.source_code).trim_right();
	String directive = raw[2..raw.len - 2].trim();
	self.check_directive(directive, node);
	self.buf.text(raw);
	self.check_directive_after(directive, node);
}

<*
 Pretty print a block comment.
 @param node : "The processed node"
*>
fn void C3Fmt.process_line_comment(&self, TSNode node, bool is_trailing = false)
{
	String raw = node.get_text(self.source_code).trim_right();
	String directive = raw[2..].trim();
	self.check_directive(directive, node);
	self.buf.text(raw);
	self.check_directive_after(directive, node);
}

<*
 Pretty print a doc comment.
 @param node : "The processed node"
*>
fn void C3Fmt.process_doc_comment(&self, TSNode node)
{
	self.wrapping_enabled = false;
	uint named_count = ts::node_named_child_count(node);

	bool is_single_line = node.start_point().row == node.end_point().row;
	if (is_single_line && self.config.max_line_length > 0)
	{
		usz indent_cols = (usz)self.indent_level * (usz)(self.config.use_tabs ? self.config.tab_size : self.config.indent_width);
		if (indent_cols + node.get_text(self.source_code).len > self.config.max_line_length)
		{
			is_single_line = false;
		}
	}

	self.buf.text("<*");
	if (is_single_line)
	{
		self.buf.space();
	}
	else
	{
		self.buf.newline();
	}

	for (uint i = 0; i < named_count; ++i)
	{
		TSNode child = ts::node_named_child(node, i);

		if (!is_single_line)
		{
			int blank_line_amount = 0;
			if (i > 0)
			{
				TSNode sibling = ts::node_named_child(node, i - 1);
				blank_line_amount = (int)child.start_point_row()
					- (int)sibling.end_point_row();
			}
			blank_line_amount = min(
				blank_line_amount,
				(int)self.config.max_blank_line_between_statements + 1
			);

			// Cap newline between text and contract at 1
			if(child.type() == "doc_comment_contract")
			{
				blank_line_amount = min(blank_line_amount, 2);
			}

			for (int j = 0; j < blank_line_amount - 1; ++j)
			{
				self.buf.newline();
			}
			self.buf.space();
		}
		else if (i > 0)
		{
			self.buf.space();
		}

		if (is_single_line)
		{
			if (child.type() == "doc_comment_contract") {
				self.process_composite(child, skip_space_type: { "(", ")", "," }, skip_space_if_after: { "(" });
			} else {
				self.buf.text(child.get_text(self.source_code).trim());
			}
		}
		else
		{
			self.process_node(child, inside_doc_comment: true);
		}
	}

	if (is_single_line)
	{
		self.buf.space();
	}
	else if (named_count == 0)
	{
		self.buf.newline();
	}

	self.buf.text("*>");
	self.buf.newline();
	self.wrapping_enabled = true;
}

fn void C3Fmt.process_doc_comment_text(&self, TSNode node)
{
    String raw_text = node.get_text(self.source_code);
    String[] lines = raw_text.split(mem, "\n");
    defer free(lines);

    usz indent_cols = (usz)self.indent_level * (usz)(self.config.use_tabs ? self.config.tab_size : self.config.indent_width);
    usz prefix_cols = indent_cols + 1;
    usz max_len = self.config.max_line_length;
    usz target_width = (max_len > prefix_cols) ? (max_len - prefix_cols) : 0;

    sz start = 0;
    while (start < lines.len && lines[start].trim() == "") start++;
    sz end = (sz)lines.len - 1;
    while (end >= start && lines[end].trim() == "") end--;

    if (start > end) return;

    bool first_emitted_line = true;

    for (sz i = start; i <= end; ++i)
    {
        String raw_line = lines[i];
        String line = raw_line.trim();

        if (line == "")
        {
            self.buf.newline();
            first_emitted_line = false;
            continue;
        }

        // Preserve existing indentation (ex: code blocks)
        usz indent_chars = 0;
        for (usz j = 0; j < raw_line.len && (raw_line[j] == ' ' || raw_line[j] == '\t'); j++) indent_chars++;
        if (indent_chars > 1)
        {
            if (!first_emitted_line) self.buf.space();
            self.buf.text(raw_line[1..].trim_right());
            self.buf.newline();
            first_emitted_line = false;
            continue;
        }

        if (max_len > 0 && target_width > 0 && (usz)line.len > target_width)
        {
            String[] words = line.split(mem, " ");
            defer free(words);

            usz current_line_len = 0;

            foreach (w : words)
            {
                if (w == "") continue;

                if (current_line_len > 0)
                {
                    if (current_line_len + 1 + (usz)w.len > target_width)
                    {
                        self.buf.newline();
                        first_emitted_line = false;

                        if (!first_emitted_line) self.buf.space();
                        self.buf.text(w);
                        current_line_len = (usz)w.len;
                    }
                    else
                    {
                        self.buf.space();
                        self.buf.text(w);
                        current_line_len += 1 + (usz)w.len;
                    }
                }
                else
                {
                    if (!first_emitted_line) self.buf.space();
                    self.buf.text(w);
                    current_line_len = (usz)w.len;
                }
            }

            if (current_line_len > 0)
            {
                self.buf.newline();
                first_emitted_line = false;
            }
        }
        else
        {
            if (!first_emitted_line) self.buf.space();
            self.buf.text(line);
            self.buf.newline();
            first_emitted_line = false;
        }
    }
}

fn void C3Fmt.collapse_single_line(&self, sz start_idx)
{
	sz total_len = self.buf.len();
	if (total_len <= start_idx) return;

	for (sz i = start_idx; i < total_len; i++)
	{
		Token t = self.buf[i];
		if (t.kind == TokenKind.INDENT)
		{
			self.indent_level--;
		}
		else if (t.kind == TokenKind.DEDENT)
		{
			self.indent_level++;
		}
	}

	bool last_was_space = false;
	sz write_idx = start_idx;
	for (sz read_idx = start_idx; read_idx < total_len; read_idx++)
	{
		Token t = self.buf[read_idx];

		if (t.kind == NEWLINE || t.kind == INDENT || t.kind == DEDENT)
		{
			if (!last_was_space && write_idx > start_idx)
			{
				self.buf[write_idx++] = token::space();
				last_was_space = true;
			}
		}
		else if (t.kind == WRAP_POINT || t.kind == BEGIN_WRAP_GROUP)
		{
			// skip
		}
		else
		{
			last_was_space = (t.kind == SPACE);
			self.buf[write_idx++] = t;
		}
	}

	// Drop the space left by the final newline, so a trailing comment attached
	// afterwards doesn't end up with an extra space.
	if (last_was_space && write_idx > start_idx) write_idx--;

	while (self.buf.len() > write_idx)
	{
		(void)self.buf.pop();
	}
	self.buf.push(token::newline());
}

const usz CASE_ALIGN_MAX_PADDING = 32;

<* A `case`/`default`/`$case`/`$default` whose label and body fit on one line. *>
fn bool is_one_line_case(TSNode node)
{
	if (ts::node_is_null(node)) return false;
	String type = node.type();
	if (type != "case_stmt" && type != "default_stmt" && type != "ct_case_stmt") return false;
	if (node.start_point_row() != node.end_point_row()) return false;

	bool after_colon = false;
	for (uint i = 0; i < ts::node_child_count(node); ++i)
	{
		TSNode child = ts::node_child(node, i);
		if (child.type() == ":")
		{
			after_colon = true;
		}
		else if (after_colon && ts::node_is_named(child) && !child.is_comment())
		{
			return true;
		}
	}
	return false; // empty label (fallthrough)
}

<*
 The one-line case right before/after `node` on the adjacent line, skipping a
 trailing comment sharing a case's line. Null when the run of one-liners ends.
*>
fn TSNode adjacent_one_line_case(TSNode node, bool forward)
{
	TSNode other = forward ? ts::node_next_named_sibling(node) : ts::node_prev_named_sibling(node);
	if (!ts::node_is_null(other) && other.is_comment())
	{
		// Only a trailing comment (same line as the case before it) can be skipped.
		TSNode owner = forward ? node : ts::node_prev_named_sibling(other);
		if (ts::node_is_null(owner) || other.start_point_row() != owner.end_point_row()) return (TSNode){};
		other = forward ? ts::node_next_named_sibling(other) : owner;
	}
	if (!is_one_line_case(other)) return (TSNode){};

	TSNode first = forward ? node : other;
	TSNode second = forward ? other : node;
	if (second.start_point_row() != first.end_point_row() + 1) return (TSNode){};
	return other;
}

<* Formatted width of a case label, up to and including its `:`. *>
fn usz C3Fmt.case_label_width(&self, TSNode node)
{
	sz start = self.buf.len();
	usz start_col = self.current_column();
	for (uint i = 0; i < ts::node_child_count(node); ++i)
	{
		TSNode child = ts::node_child(node, i);
		if (i > 0 && child.type() != ":") self.buf.space();
		if (ts::node_is_named(child))
		{
			self.process_node(child);
		}
		else
		{
			self.buf.text(child.get_text(self.source_code));
		}
		if (child.type() == ":") break;
	}
	usz width = self.current_column() - start_col;
	while (self.buf.len() > start) (void)self.pop_token();
	return width;
}

<*
 Column right after the widest label of the run of consecutive one-line cases
 containing `node`, so their bodies line up. 0 when there's nothing to align.
*>
fn usz C3Fmt.case_align_col(&self, TSNode node)
{
	if (!self.config.align_case_bodies || !is_one_line_case(node)) return 0;

	usz max_width = self.case_label_width(node);
	usz min_width = max_width;
	uint count = 1;
	foreach (bool forward : { false, true })
	{
		TSNode cur = node;
		while (true)
		{
			TSNode other = adjacent_one_line_case(cur, forward);
			if (ts::node_is_null(other)) break;
			usz width = self.case_label_width(other);
			max_width = max(max_width, width);
			min_width = min(min_width, width);
			count++;
			cur = other;
		}
	}
	if (count < 2) return 0;
	// One very long label would push every body far right: leave such runs alone.
	// 32 is the largest gap found in hand-aligned runs of the c3 stdlib.
	if (max_width - min_width > CASE_ALIGN_MAX_PADDING) return 0;

	usz col = self.current_column() + max_width;
	return col > 80 ? 0 : col; // same cap as assignment alignment
}

<*
 Process a node of an unknown type
*>
fn void C3Fmt.process_node(
	&self,
	TSNode node,
	bool inside_compound = false,
	bool inside_doc_comment = false
)
{
	switch (node.type())
	{
		/* ======================================== */
		/* TOP-LEVEL */
		/* ======================================== */
		case "source_file":
			self.process_compound(node);
		case "hashbang_line":
			self.process_comment(node);
			self.buf.newline();

		/* ======================================== */
		/* FUNCTIONS, MACROS & LAMBDAS */
		/* ======================================== */
		case "func_declaration":
			self.process_composite(
				node,
				skip_space_type: { ";", "func_param_list", "generic_param_list", "generic_arg_list" },
			);
		case "interface_func_declaration":
			self.process_composite(
				node,
				skip_space_type: { ";", "func_param_list", "generic_param_list", "generic_arg_list" },
				append_newline: true
			);
		case "func_definition":
			self.process_composite(
				node,
				skip_space_type: { "func_param_list", "macro_func_body", "generic_param_list", "generic_arg_list" },
				append_newline: true
			);
		case "func_header":
			self.process_composite(
				node,
				skip_space_type: { "." },
				skip_space_if_after: { "." },
			);
		case "func_param_list":
			bool force_wrap = node.ends_with_trailing_comma(")");
			usz id = self.begin_wrap_group(WRAP_PRIO_PARAM_LIST, force_wrap);
			self.process_composite(
				node,
				skip_space_type: { ")", "," },
				skip_space_if_after: { "(" },
				add_wrap_point_fn: fn (String type, String field, usz id)
			{
				switch (type)
				{
					case "param":
						return { .indent = 1, .group_id = id };
					case ")":
						return { .indent = 0, .group_id = id };
					default:
						return NO_WRAP~;
				}
			}, group_id: id);
		case "param":
			// Special handling for "...":
			// - Typed:   "int ...args"  (space before "...", no space after)
			// - Untyped: "args..."       (no space before "...", nothing after)
			for (uint i = 0; i < ts::node_child_count(node); ++i)
			{
				TSNode child = ts::node_child(node, i);
				String type = child.type();
				String prev_type = i > 0 ? ts::node_child(node, i - 1).type() : "";
				String prev_field = i > 0 ? ts::node_child(node, i - 1).field_name() : "";

				if (i > 0 && type != "..." && prev_type != "..." && type != "&" && prev_type != "&")
				{
					self.buf.space();
				}
				if (type == "..." && prev_field == "type") self.buf.space();

				if (child.is_comment())
				{
					self.process_comment(child);
				}
				else if (ts::node_is_named(child))
				{
					self.process_node(child);
				}
				else
				{
					self.buf.text(child.get_text(self.source_code));
				}
			}
		case "param_default":
			self.process_composite(node);
		case "lambda_declaration":
			self.process_composite(node);
		case "macro_declaration":
			self.process_composite(
				node,
				skip_space_type: { "macro_param_list", "macro_func_body" },
				append_newline: true
			);
		case "macro_header":
			self.process_composite(
				node,
				skip_space_type: { "." },
				skip_space_if_after: { "." },
			);
		case "macro_param_list":
			if (node.has_child_of_type("param"))
			{
				bool force_wrap = node.ends_with_trailing_comma(")");
				usz id = self.begin_wrap_group(WRAP_PRIO_PARAM_LIST, force_wrap);
				self.process_composite(
					node,
					skip_space_type: { ")", ",", ";" },
					skip_space_if_after: { "(" },
					add_wrap_point_fn: fn (String type, String field, usz id)
				{
					switch (type)
					{
						case "param":
							return { .indent = 1, .group_id = id };
						case ")":
							return { .indent = 0, .group_id = id };
						default:
							return NO_WRAP~;
					}
				}, group_id: id);
			}
			else
			{
				self.process_composite(
					node,
					skip_space_type: { ")", ",", ";" },
					skip_space_if_after: { "(" }
				);
			}
		case "trailing_block_param":
			self.process_sequence(node);
		case "macro_func_body":
			TSNode child = ts::node_child(node, 0);
			switch (child.type())
			{
				case "compound_stmt":
					bool need_newline;
					TSNode parent = ts::node_parent(node);
					if (!ts::node_is_null(parent) && ts::node_type(parent) == "func_definition" && self.config.brace_style == C_KR) {
						need_newline = true;
					}
					self.open_brace(force_newline: need_newline || inside_compound);
					self.process_compound(child);
					self.close_brace();
				case "implies_body":
					self.buf.space();
					self.process_composite(node, append_newline: false);
				case "=>":
					self.buf.space();
					self.process_composite(node, append_newline: false);
				case "call_expr":
					self.buf.space();
					self.buf.text("=>");
					self.buf.space();
					self.process_node(child);
			}
		case "implies_body":
			self.process_composite(node);
		case "=>":
			self.process_composite(node);

		/* ======================================== */
		/* DECLARATION */
		/* ======================================== */
		case "struct_declaration":
			self.process_composite(
				node,
				skip_space_type: { "generic_param_list", "generic_arg_list" },
				append_newline: true
			);
		case "struct_body":
			self.open_brace();
			self.process_compound(node);
			self.close_brace();
		case "struct_member_declaration":
			self.process_composite(node, append_newline: true);
		case "enum_declaration":
			self.process_composite(
				node,
				skip_space_type: { "generic_param_list", "generic_arg_list" },
				append_newline: true
			);
		case "constdef_declaration":
			self.process_composite(
				node,
				skip_space_type: { "generic_param_list", "generic_arg_list" },
				append_newline: true
			);
		case "enum_spec":
			self.process_composite(node);
		case "enum_body":
			self.open_brace();
			self.process_compound(node);
			self.close_brace();
		case "enum_constant":
			self.process_composite(node);

			bool has_comma = false;
			TSNode parent = ts::node_parent(node);
			bool start_searching;
			for (uint i = 0; i < ts::node_child_count(parent); ++i)
			{
				TSNode child = ts::node_child(parent, i);
				if (ts::node_eq(child, node))
				{
					start_searching = true;
				}
				if (start_searching)
				{
					if (child.type() == ",")
					{
						has_comma = true;
						break;
					}
					if (child.type() == "}")
					{
						break;
					}
				}
			}

			if (has_comma)
			{
				self.buf.text(",");
			}

			if (inside_compound) self.buf.newline();
		case "enum_arg":
			self.process_composite(node);
		case "enum_param_list":
			self.process_composite(
				node,
				skip_space_type: { ",", ")" },
				skip_space_if_after: { "(" }
			);
		case "enum_param":
			self.process_composite(node);
		case "bitstruct_declaration":
			self.process_composite(
				node,
				skip_space_type: { "generic_param_list", "generic_arg_list" },
				append_newline: true
			);
		case "bitstruct_body":
			self.open_brace();
			self.process_compound(node);
			self.close_brace();
		case "bitstruct_member_declaration":
			self.process_composite(
				node,
				skip_space_type: { "..", ";" },
				skip_space_if_after: { ".." },
				append_newline: true
			);
		case "interface_declaration":
			self.process_composite(
				node,
				skip_space_type: { "," },
				append_newline: true
			);
		case "interface_body":
			self.open_brace();
			self.process_compound(node);
			self.close_brace();
		case "faultdef_declaration":
			uint start_row = node.start_point().row;
			bool has_body = false;
			for (uint i = 0; i < ts::node_child_count(node); ++i)
			{
				TSNode child = ts::node_child(node, i);
				if (is_fault_keyword(child.type()))
				{
					start_row = child.start_point().row;
				}
				if (child.type() == "excuse_body") has_body = true;
			}

			// `excuse { A, B }` / `faultset { A, B }`
			if (has_body)
			{
				for (uint i = 0; i < ts::node_child_count(node); ++i)
				{
					TSNode child = ts::node_child(node, i);
					String type = child.type();
					switch
					{
						case type == "excuse_body":
							self.process_node(child);
							self.buf.newline();
						case child.is_comment():
							self.buf.space();
							self.buf.inline_comment(child.get_text(self.source_code).trim_right());
						case ts::node_is_named(child):
							self.process_node(child);
						default:
							self.buf.text(child.get_text(self.source_code));
					}
				}
				return;
			}

			bool is_multi = start_row != node.end_point().row;
			usz id = 0;
			bool has_const = false;
			for (uint i = 0; i < ts::node_child_count(node); ++i)
			{
				TSNode child = ts::node_child(node, i);
				String type = child.type();

				if (type == "doc_comment")
				{
					self.process_node(child);
					continue;
				}

				if (is_fault_keyword(type))
				{
					self.buf.text(type);
					if (is_multi)
					{
						self.buf.newline();
						self.indent();
						// Already one-per-line: keep it that way so the output is stable.
						id = self.begin_wrap_group(WRAP_PRIO_FAULTDEF, force_wrap: true);
					}
					else
					{
						id = self.begin_wrap_group(WRAP_PRIO_FAULTDEF);
					}
					continue;
				}

				if (type == ";")
				{
					if (is_multi)
					{
						self.dedent();
					}
					self.buf.text(";");
					self.buf.newline();
					continue;
				}

				if (i > 0 && type != "," && type != ";")
				{
					// Avoid space after faultdef if is_multi
					// AND avoid space after a line comment (which already broke the line)
					if (!(is_fault_keyword(ts::node_child(node, i - 1).type()) && is_multi)
						&& ts::node_child(node, i - 1).type() != "line_comment")
					{
						self.buf.space();
					}
				}

				if (type == "const_ident" && self.wrapping_enabled)
				{
					if (!is_multi || has_const)
					{
						self.buf.wrap_point({
							.indent = is_multi ? 0 : 1,
							.group_id = id
						});
					}
					has_const = true;
				}

				if (child.is_comment())
				{
					String comment_str = child.get_text(self.source_code).trim_right();
					self.check_directive(comment_str, child);
					self.buf.inline_comment(comment_str);
					self.check_directive_after(comment_str, child);
				}
				else if (ts::node_is_named(child))
				{
					self.process_node(child);
				}
				else
				{
					self.buf.text(child.get_text(self.source_code));
				}
			}
		case "excuse_body":
			// One fault per line, keeping doc comments, attributes, trailing comments and blank lines.
			self.open_brace();
			bool line_open = false;
			TSNode prev;
			bool has_prev = false;
			for (uint i = 0; i < ts::node_child_count(node); ++i)
			{
				TSNode child = ts::node_child(node, i);
				String type = child.type();

				if (type == "{") continue;
				if (type == "}")
				{
					if (line_open) self.buf.newline();
					self.close_brace();
					break;
				}

				bool trailing = has_prev && child.start_point_row() == prev.end_point_row();
				bool starts_entry = type == "doc_comment"
					|| (type == "const_ident" && !(has_prev && prev.type() == "doc_comment"))
					|| (child.is_comment() && !trailing);

				if (starts_entry)
				{
					if (line_open) self.buf.newline();
					if (has_prev)
					{
						int blank = (int)child.start_point_row() - (int)prev.end_point_row() - 1;
						blank = min(blank, (int)self.config.max_blank_line_between_statements);
						for (int j = 0; j < blank; ++j) self.buf.newline();
					}
				}

				switch
				{
					case child.is_comment():
						if (trailing) self.buf.space();
						self.buf.inline_comment(child.get_text(self.source_code).trim_right());
						line_open = true;
					case type == "doc_comment":
						self.process_node(child);
						line_open = false;
					case type == "attributes":
						self.buf.space();
						self.process_node(child);
					case type == ",":
						self.buf.text(",");
					default:
						self.buf.text(child.get_text(self.source_code));
						line_open = true;
				}

				prev = child;
				has_prev = true;
			}
		case "attrdef_declaration":
			self.process_composite(
				node,
				skip_space_type: { ";", "attribute_param_list" },
				append_newline: true
			);
		case "module_declaration":
			self.process_composite(
				node,
				skip_space_type: { ",", ";" },
				append_newline: true
			);
		case "import_declaration":
			self.process_composite(
				node,
				skip_space_type: { ",", ";" },
				append_newline: true
			);
		case "import_path":
			self.process_composite(node);
		case "path_ident":
			self.process_sequence(node);
		case "module_resolution":
			self.process_sequence(node);
		case "path_type_ident":
			self.process_sequence(node);
		case "path_at_type_ident":
			self.process_sequence(node);
		case "typedef_declaration":
			self.process_composite(node, append_newline: true);
		case "alias_declaration":
			self.process_composite(node, append_newline: true);
		case "func_signature":
			self.process_composite(
				node,
				skip_space_type: { "func_param_list", "generic_param_list", "generic_arg_list" }
			);
		case "var_declaration":
			self.process_composite(node);

		/* ======================================== */
		/* EXPRESSIONS */
		/* ======================================== */
		case "call_inline_attributes":
			self.process_composite(node);
		case "attributes":
			self.process_composite(node);
		case "attribute":
			self.process_sequence(node);
		case "attribute_arg_list":
			self.process_composite(
				node,
				skip_space_type: { ",", ")" },
				skip_space_if_after: { "(" },
			);
		case "attribute_arg":
			self.process_sequence(node);
		case "access_ident":
			self.process_sequence(node);
		case "access_eval":
			self.process_sequence(node);
		case "flat_path":
			self.process_sequence(node);
		case "type":
			self.process_sequence(node);
		case "type_suffix":
			self.process_composite(
				node,
				skip_space_type: { "[<", ">]", "[", "]" },
				skip_space_if_after: { "[<", "[" }
			);
		case "identifier_list":
			self.process_composite(node, skip_space_type: { "," });
		case "attribute_list":
			self.process_composite(node, skip_space_type: { "," },);
		case "attribute_param_list":
			self.process_composite(
				node,
				skip_space_type: { ",", ")" },
				skip_space_if_after: { "(" },
			);
		case "paren_cond":
			self.process_composite(
				node,
				skip_space_type: { ")" },
				skip_space_if_after: { "(" },
			);
		case "try_unwrap":
			self.process_composite(node);
		case "catch_unwrap_list":
			self.process_composite(
				node,
				skip_space_type: { "," },
				skip_space_if_after: { "(" },
			);
		case "catch_unwrap":
			self.process_composite(node);
		case "call_expr":
			self.process_composite(node, skip_space_type: { "call_arg_list", "generic_arg_list" });
		case "call_arg_list":
			if (node.has_child_of_type("call_arg"))
			{
				bool force_wrap = node.ends_with_trailing_comma(")");
				usz id = self.begin_wrap_group(WRAP_PRIO_CALL_ARG, force_wrap);
				self.process_composite(
					node,
					skip_space_type: { ")", "," },
					skip_space_if_after: { "(" },
					add_wrap_point_fn: fn (String type, String field, usz id)
				{
					switch (type)
					{
						case ")":
							return { .indent = 0, .group_id = id };
						case "call_arg":
							return { .indent = 1, .group_id = id };
						default:
							return NO_WRAP~;
					}
				}, group_id: id);
			}
			else
			{
				self.process_composite(
					node,
					skip_space_type: { ")", "," },
					skip_space_if_after: { "(" }
				);
			}
		case "call_args":
			self.process_composite(node);
		case "call_arg":
			self.process_composite(
				node,
				skip_space_type: { ":", "range_expr", "[", "]" },
				skip_space_if_after: { "[", "..." },
			);
		case "ternary_expr":
		case "elvis_orelse_expr":
			// A ternary in an alternative/consequence position is part of a ternary chain.
			bool is_chained =
				ts::node_parent(node).type() == "ternary_expr"
				&& (node.field_name() == "alternative" || node.field_name() == "consequence");

			usz expr_id = 0;

			// Chained ternaries share a wrap group so the entire chain breaks consistently.
			if (is_chained)
			{
				foreach_r (item : self.buf)
				{
					if (item.kind == WRAP_POINT || item.kind == BEGIN_WRAP_GROUP)
					{
						expr_id = item.wrap_point.group_id;
						break;
					}
				}
			}

			// Reuse the enclosing chain's group_id, otherwise create a new group.
			expr_id = expr_id ?: self.begin_wrap_group(WRAP_PRIO_COND_EXPR);

			bool is_chain_root = false;
			for (uint i = 0; i < ts::node_child_count(node); ++i)
			{
				TSNode child = ts::node_child(node, i);
				String field = child.field_name();
				if (child.type() == "ternary_expr" && (field == "alternative" || field == "consequence"))
				{
					is_chain_root = true;
					break;
				}
			}

			if (is_chained || is_chain_root)
			{
				// Chains break before each `:` only, keeping `cond ? value` together on each line.
				self.process_composite(node, add_wrap_point_fn: fn (String type, String field, usz id)
				{
					return type == ":" ? { .indent = 1, .group_id = id } : NO_WRAP~;
				}, group_id: expr_id);
			}
			else
			{
				// A single ternary breaks before both `?` and `:`. Since COND_EXPR has a higher
				// priority than BINARY_EXPR, the condition stays on one line when possible.
				self.process_composite(node, add_wrap_point_fn: fn (String type, String field, usz id)
				{
					return type == "?" || type == ":" ? { .indent = 1, .group_id = id } : NO_WRAP~;
				}, group_id: expr_id);
			}
		case "maybe_deref_expr":
			self.process_sequence(node);
		case "binary_expr":
			usz id = self.begin_wrap_group(WRAP_PRIO_BINARY_EXPR);
			self.process_composite(
				node,
				add_wrap_point_fn: fn (String type, String field, usz id)
			{
				if(type == "<" || type == "<=" || type == ">" || type == ">=") {
					return NO_WRAP~;
				}
				switch (field)
				{
					case "operator":
						return { .indent = 1, .group_id = id };
					default:
						return NO_WRAP~;
				}
			}, group_id: id);
		case "assignment_expr":
			self.process_composite(node);
		case "paren_expr":
			self.process_composite(
				node,
				skip_space_type: { ")" },
				skip_space_if_after: { "(" },
			);
		case "lambda_expr":
			self.process_composite(node);
		case "type_paren_expr":
			self.process_composite(
				node,
				skip_space_type: { ")" },
				skip_space_if_after: { "(" },
			);
		case "initializer_list":
			if (node.has_child_of_type("initializer_element"))
			{
				bool is_manual_multiline = node.start_point_row() != node.end_point_row();

				uint child_count = ts::node_child_count(node);
				bool has_trailing_comma = false;
				for (int i = (int)child_count - 1; i >= 0; i--)
				{
					TSNode child = ts::node_child(node, (uint)i);
					if (child.type() == "}" || child.is_comment()) continue;
					if (child.type() == ",") has_trailing_comma = true;
					break;
				}

				uint count = ts::node_named_child_count(node);
				if (is_manual_multiline && count > 10 && !has_trailing_comma)
				{
					self.process_composite(node, skip_space_type: { "," }, respect_input_newlines: true);
				}
				else
				{
					usz id = self.begin_wrap_group(WRAP_PRIO_INITIALIZER, has_trailing_comma);
					self.process_composite(
						node,
						skip_space_type: { "," },
						add_wrap_point_fn: fn (String type, String field, usz id)
					{
						switch (type)
						{
							case "initializer_element":
								return { .indent = 1, .group_id = id };
							case "}":
								return { .indent = 0, .group_id = id };
							default:
								return NO_WRAP~;
						}
					}, group_id: id);
				}
			}
			else
			{
				self.process_composite(node, skip_space_type: { "," });
			}
		case "comma_decl_or_expr":
			self.process_composite(
				node,
				skip_space_type: { ",", ")" },
				skip_space_if_after: { "(" }
			);
		case "interface_impl_list":
			self.process_composite(
				node,
				skip_space_type: { ",", ")" },
				skip_space_if_after: { "(" }
			);
		case "trailing_generic_expr":
			self.process_composite(node, skip_space_type: { "generic_arg_list" });
		case "generic_type_ident":
			self.process_composite(node, skip_space_type: { "generic_arg_list" });
		case "generic_arg_list":
			self.process_composite(
				node,
				skip_space_type: { "}", ">", "," },
				skip_space_if_after: { "{", "<" },
			);
		case "generic_param_list":
			self.process_composite(
				node,
				skip_space_type: { ">", "," },
				skip_space_if_after: { "<" },
			);
		case "initializer_element":
			self.process_composite(node, skip_space_if_after: { "..." });
		case "param_path":
			self.process_sequence(node);
		case "typed_initializer_list":
			self.process_composite(
				node,
				skip_space_type: { ")" },
				skip_space_if_after: { "(" },
			);
		case "param_path_element":
		case "unary_expr":
		case "update_expr":
		case "optional_expr":
		case "cast_expr":
		case "field_expr":
			if (node.has_child_of_type(".")
				&& ts::node_parent(node).type() != "param_path")
			{
				bool is_method_chain = node.has_child_of_type("call_expr")
					&& ts::node_parent(node).type() == "call_expr";
				if (is_method_chain)
				{
					usz id = self.begin_wrap_group(WRAP_PRIO_METHOD_CHAIN);
					self.process_sequence(
						node,
						add_wrap_point_fn: fn (String type, String field, usz id)
					{
						switch (type)
						{
							case ".":
								return { .indent = 1, .group_id = id };
							default:
								return NO_WRAP~;
						}
					}, group_id: id);
				}
				else
				{
					self.process_sequence(node);
				}
			}
			else
			{
				self.process_sequence(node);
			}
		case "subscript_expr":
		case "range_expr":
		case "rethrow_expr":
		case "type_access_expr":
			self.process_sequence(node);


		/* ======================================== */
		/* STATEMENTS & CONTROL FLOW */
		/* ======================================== */
		case "compound_stmt":
			if (inside_compound)
			{
				self.buf.text("{");
				self.buf.newline();
				self.indent();
			}
			else
			{
				self.open_brace();
			}
			self.process_compound(node);
			self.close_brace();

			if (inside_compound)
			{
				self.buf.newline();
			}
		case "var_stmt":
			self.process_composite(node, append_newline: true);
		case "expr_stmt":
			self.process_composite(
				node,
				skip_space_type: { ";", ",", ")", "(" },
				skip_space_if_after: { "(" },
				append_newline: true
			);
		case "defer_stmt":
			self.process_composite(
				node,
				append_newline: node.has_child_of_type("compound_stmt")
			);
		case "defer_catch_ident":
			// `(catch err)` is followed by the deferred statement: the body decides the layout.
			self.process_composite(
				node,
				skip_space_type: { ")" },
				skip_space_if_after: { "(" }
			);
		case "return_stmt":
			self.process_composite(node, append_newline: true);
		case "break_stmt":
			self.process_composite(node, append_newline: true);
		case "nextcase_stmt":
			self.process_composite(
				node,
				skip_space_type: { ";", ":" },
				append_newline: true
			);
		case "continue_stmt":
			self.process_composite(node, append_newline: true);
		case "assert_stmt":
			self.process_composite(
				node,
				skip_space_type: { ",", ";", ")" },
				skip_space_if_after: { "assert", "(" },
				append_newline: true
			);
		case "for_stmt":
			TSNode body = node.get_child_with_field("body");
			self.process_composite(
				node,
				append_newline: (body.type() == "compound_stmt" || body.type() == ";")
			);
		case "for_cond":
			self.process_composite(
				node,
				skip_space_type: { ";", ")" },
				skip_space_if_after: { "(" },
			);
		case "foreach_stmt":
			TSNode body = node.get_child_with_field("body");
			self.process_composite(
				node,
				append_newline: body.type() == "compound_stmt"
			);
		case "foreach_cond":
			self.process_composite(
				node,
				skip_space_type: { ",", ")" },
				skip_space_if_after: { "(" },
			);
		case "foreach_var":
			self.process_composite(node, skip_space_if_after: { "&" },);
		case "while_stmt":
			TSNode body = node.get_child_with_field("body");
			self.process_composite(
				node,
				append_newline: body.type() == "compound_stmt"
			);
		case "do_stmt":
			self.process_composite(node, append_newline: true);
		case "if_stmt":
			if (ts::node_parent(node).type() == "else_part") break;
			TSNode curr = node;
			while (true)
			{
				TSNode body = curr.get_child_with_field("body");
				TSNode else_part = {};
				for (uint i = 0; i < ts::node_child_count(curr); ++i)
				{
					TSNode child = ts::node_child(curr, i);
					if (child.type() == "else_part")
					{
						else_part = child;
						break;
					}
				}
				if (ts::node_is_null(else_part))
				{
					self.process_composite(
						curr,
						append_newline: body.type() == "compound_stmt"
					);
					break;
				}
				self.process_composite(
					curr,
					skip_child_type: { "else_part" }
				);
				if (!self.config.else_on_newline || self.config.brace_style == K_AND_R)
				{
					self.buf.space();
				}
				else if (self.config.else_on_newline)
				{
					self.buf.newline();
				}
				else
				{
					self.buf.space();
				}

				TSNode next_if = {};
				for (uint i = 0; i < ts::node_child_count(else_part); ++i)
				{
					TSNode child = ts::node_child(else_part, i);
					if (child.type() == "if_stmt")
					{
						next_if = child;
						break;
					}
				}
				if (!ts::node_is_null(next_if))
				{
					self.process_composite(
						else_part,
						skip_child_type: { "if_stmt" }
					);
					self.buf.space();
					curr = next_if;
				}
				else
				{
					self.process_composite(
						else_part,
						append_newline: true
					);
					break;
				}
			}
		case "else_part":
			// Processed by "if_stmt" case
			break;
		case "switch_stmt":
			self.process_composite(
				node,
				skip_space_type: { "switch_body" },
				append_newline: true
			);
		case "switch_body":
			self.open_brace();
			self.process_compound(node);
			self.close_brace();
		case "case_stmt":
		case "default_stmt":
			self.pending_case_align = self.case_align_col(node);
			self.process_uncanny_scope(node, ":");
		case "case_range":
			self.process_sequence(node);
		case "asm_block_stmt":
			self.process_asm_block_stmt(node);
		case "asm_stmt":
			self.process_composite(
				node,
				skip_space_type: { ";", "," },
				append_newline: true
			);
		case "asm_instr":
			self.buf.text(node.get_text(self.source_code));
		case "asm_expr":
			self.process_sequence(node);
		case "asm_addr":
			self.process_composite(
				node,
				skip_space_type: { "]" },
				skip_space_if_after: { "[" }
			);
		case "ct_assert_stmt":
		case "ct_error_stmt":
			self.process_composite(
				node,
				skip_space_type: { ";", ")", "," },
				skip_space_if_after: { "(" },
				append_newline: true
			);
		case "ct_expand_stmt":
			self.process_composite(
				node,
				skip_space_type: { ";", ")" },
				skip_space_if_after: { "(" },
				append_newline: true
			);
		case "ct_echo_stmt":
			self.process_composite(node, append_newline: true);
		case "ct_include_stmt":
			self.process_composite(node, append_newline: true);
		case "ct_exec_stmt":
			self.process_composite(
				node,
				skip_space_type: { ";", ")", "," },
				skip_space_if_after: { "(" },
				append_newline: true
			);
		case "ct_stmt_body":
			self.process_compound(node);
		case "ct_if_stmt":
			self.process_uncanny_scope(
				node,
				scope_enter_type: "ct_if_cond",
				scope_exit_type: "$endif"
			);
		case "ct_if_cond":
			self.process_sequence(node);
		case "ct_else_stmt":
			self.dedent(); // restick
			self.process_uncanny_scope(node, scope_enter_type: "$else");
			if (try t = self.buf.last()) {
				if (t.kind == DEDENT) (void)self.pop_token();
			}
		case "ct_for_stmt":
			self.process_uncanny_scope(node, scope_exit_type: "$endfor");
		case "ct_for_cond":
			self.process_composite(node);
		case "ct_foreach_stmt":
			self.process_uncanny_scope(node, scope_exit_type: "$endforeach");
		case "ct_foreach_cond":
			self.process_composite(node, skip_space_type: { "," },);
		case "ct_switch_stmt":
			self.process_uncanny_scope(node, scope_exit_type: "$endswitch");
		case "ct_switch_cond":
			self.process_composite(node, skip_space_type: { "," },);
		case "ct_case_stmt":
			// Same layout rules as runtime `case` (#35).
			self.pending_case_align = self.case_align_col(node);
			self.process_uncanny_scope(node, ":");

		/* ======================================== */
		/* COMMENTS */
		/* ======================================== */
		case "block_comment":
			self.process_block_comment(node);
			self.buf.newline();
		case "line_comment":
			self.process_line_comment(node);
			self.buf.newline();
		case "doc_comment":
			self.process_doc_comment(node);
		case "doc_comment_text":
			self.process_doc_comment_text(node);
		case "doc_comment_contract":
			self.process_composite(
				node,
				skip_space_type: { "(", ")", ",", "?" },
				skip_space_if_after: { "(" },
				append_newline: true
			);
		case "doc_comment_require_parameter":
			self.process_composite(
				node,
				skip_space_type: { "]" },
				skip_space_if_after: { "[" }
			);

		/* ======================================== */
		/* COMMON LEAVES */
		/* ======================================== */
		case "ident":
		case "ident_expr":
		case "ct_ident":
		case "at_ident":
		case "hash_ident":
		case "const_ident":
		case "ct_const_ident":
		case "type_ident":
		case "base_type_name":
		case "ct_type_ident":
		case "at_type_ident":
		case "builtin":
		case "builtin_const":
		case "$feature":
		case "$defined":
		case "$typeof":
		case "$sizeof":
		case "$embed":
		case "$vacount":
		case "$vaconst":
		case "$vaarg":
		case "$vaexpr":
		case "$eval":
		case "$is_const":
		case "$stringify":
		case "$kindof":
		case "$assignable":
		case "integer_literal":
		case "real_literal":
		case "char_literal":
		case "string_literal":
		case "raw_string_literal":
		case "byte_literal":
		case "bytes_literal":
		case "label":
		case "label_target":
		case "true":
		case "false":
		case "null":
		case "default": // maybe not necesarry idk waiting for switch support.
		case "overload_operator":
		case "doc_comment_contract_descriptor":
			self.buf.text(node.get_text(self.source_code));

		case "bytes_expr": // space separated list of bytes_literal
		case "string_expr": // adjacent string literals (implicit concatenation)
			self.process_concat_literals(node);

		case "lengthof":
		case "$reflect":
			self.process_composite(node);
		case "ct_expr":
			self.process_composite(
				node,
				skip_space_type: { ")", "," },
				skip_space_if_after: { "(" }
			);

		// Known for not working, waiting for https://github.com/c3lang/tree-sitter-c3/issues/50
		case "const_declaration":
		case "declaration":
			self.process_composite(node);
		case "declaration_stmt":
		case "global_declaration":
			self.process_composite(node, append_newline: inside_compound);

		default:
			io::eprintfn(
				"Type %s is not supported by c3fmt (yet!). Around line %s",
				node.type(),
				node.start_point_row()
			);
			self.buf.text(node.get_text(self.source_code));
			// self.buf.newline(); // removed so we don't bork the file when we don't recognize node
			// unreachable();
	}
}
