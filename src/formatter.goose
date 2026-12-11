// Goose source formatter.
namespace formatter;

import formatter_imports;
import formatter_rules;
import lexer;

struct FormatConfig {
    indent_width: i64,
    final_newline: bool,
    compact_empty_blocks: bool = false,
    preserve_single_item_blocks: bool = false,
}

struct Writer {
    line_indent: i64,
    nesting: Indentation,
    indent_width: i64,
    compact_empty_blocks: bool,
    preserve_single_item_blocks: bool,
    previous_index: i64,
    source_newlines: i64,
    square_depth: i64,
    generic_end: i64,
    generic_delimiter_count: i64,
    loop_binding_comma: i64,
    block_contexts: i32[256],
    line_start: bool,
    pending_space: bool,
    extra_indent: bool,
    continued_line: bool,
    output: u8[>..],
}

fn writer(config: FormatConfig) -> Writer {
    return Writer {
        line_indent: 0,
        nesting: Indentation {},
        indent_width: config.indent_width,
        compact_empty_blocks: config.compact_empty_blocks,
        preserve_single_item_blocks: config.preserve_single_item_blocks,
        previous_index: -1,
        source_newlines: 0,
        square_depth: 0,
        generic_end: -1,
        generic_delimiter_count: 0,
        loop_binding_comma: -1,
        block_contexts: [0; 256],
        line_start: true,
        pending_space: false,
        extra_indent: false,
        continued_line: false,
        output: [],
    };
}

fn spaces(w: Writer&, count: i64) {
    for _ in count {
        w.output.push(' ');
    }
}

fn ensure_indent(w: Writer&, first: u8) {
    if !w.line_start {
        return;
    }
    w.line_indent = indent_level(w.nesting, first, w.extra_indent);
    w.continued_line = w.extra_indent;
    spaces(w, w.line_indent * w.indent_width);
    w.line_start = false;
    w.extra_indent = false;
}

fn write_raw(w: Writer&, text: const u8[:]) {
    if text.len == 0 {
        return;
    }
    if w.pending_space && !w.line_start && text[0] != '\n' && text[0] != '\r' {
        w.output.push(' ');
    }
    w.pending_space = false;
    if text[0] != '\n' && text[0] != '\r' {
        ensure_indent(w, text[0]);
    }
    w.output.append(text);
    let last = text[text.len - 1];
    w.line_start = last == '\n' || last == '\r';
}

fn write_char(w: Writer&, byte: u8) {
    var one: u8[1] = [byte];
    write_raw(w, one);
}

fn space(w: Writer&) {
    if !w.line_start {
        w.pending_space = true;
    }
}

fn newline(w: Writer&) {
    w.pending_space = false;
    w.extra_indent = false;
    if w.output.len > 0 && w.output[w.output.len - 1] != '\n' {
        w.output.push('\n');
    }
    w.line_start = true;
}

fn blank_line(w: Writer&) {
    if w.output.len == 0 {
        return;
    }
    newline(w);
    if w.output[w.output.len - 1] == '\n'
        && (w.output.len < 2 || w.output[w.output.len - 2] != '\n') {
        w.output.push('\n');
    }
    w.line_start = true;
}

fn push_delimiter(w: Writer&, delimiter: u8, context: i32) {
    if w.nesting.count < w.block_contexts.len {
        w.block_contexts[w.nesting.count] = context;
        let closing = closing_block_indent(w.nesting, context, w.line_indent, w.continued_line);
        advance_indentation(w.nesting, delimiter, w.line_indent, closing);
    }
}

fn is_binary_operator(text: const u8[:]) -> bool {
    return text == "=" || text == ".=" || text == "+" || text == "-" || text == "&"
        || text == ".==" || text == ".!="
        || text == "*" || text == "/" || text == "%" || text == "=="
        || text == "!=" || text == "<" || text == ">" || text == "<="
        || text == ">=" || text == "&&" || text == "||" || text == "|"
        || text == "^" || text == "<<" || text == ">>" || text == "+="
        || text == "-=" || text == "*=" || text == "/=" || text == "%="
        || text == "&=" || text == "|=" || text == "^=" || text == "<<="
        || text == ">>=" || text == "->" || text == "=>";
}

fn is_unary(tokens: lexer::Token[:], index: i64) -> bool {
    return is_unary_context(tokens, index);
}

fn continuation_operator(tokens: lexer::Token[:], index: i64, generic: bool[:], squares: i64) -> bool {
    return index >= 0 && !generic[index] && is_binary_operator(tokens[index].text)
        && !is_unary(tokens, index) && !is_array_bound(tokens, index, squares)
        && !(tokens[index].text == "&" && is_type_reference(tokens, index));
}

fn operator_continuation(tokens: lexer::Token[:], first: i64, generic: bool[:], squares: i64) -> bool {
    if first >= tokens.len || tokens[first].kind == lexer::NEWLINE {
        return false;
    }
    return continuation_operator(tokens, first, generic, squares)
        || continuation_operator(tokens, previous_significant(tokens, first), generic, squares);
}

fn function_declaration_breaks(tokens: lexer::Token[:]) -> bool[>..] {
    return function_declaration_breaks_all(tokens);
}

fn in_generic_arguments(w: Writer&, index: i64) -> bool {
    return index < w.generic_end && w.nesting.count == w.generic_delimiter_count;
}

fn in_inline_block(w: Writer&) -> bool {
    return w.nesting.count > 0 && w.block_contexts[w.nesting.count - 1] == BLOCK_INLINE;
}

fn continues_after_brace(text: const u8[:]) -> bool {
    return text == "else" || text == ";" || text == "," || text == ")" || text == "]"
        || text == "." || text == "::" || is_binary_operator(text);
}

recursive fn inline_block_end(tokens: lexer::Token[:], open: i64, compact_empty: bool) -> i64 {
    let line = tokens[open].line;
    let first = next_significant(tokens, open + 1);
    var i = first;
    var squares: i64 = 0;
    while i < tokens.len && tokens[i].end_line == line {
        let text = tokens[i].text;
        if text == "}" {
            if i == first && (!compact_empty || i != open + 1) {
                return -1;
            }
            return i;
        }
        if text == "{" {
            let close = inline_block_end(tokens, i, compact_empty);
            if close < 0 || (close > i + 1 && block_context(tokens, i) != BLOCK_STATEMENT) {
                return -1;
            }
            i = close;
            let next = next_significant(tokens, i + 1);
            if next >= tokens.len || (tokens[next].text != "}" && !continues_after_brace(tokens[next].text)) {
                return -1;
            }
        } else if text == "[" {
            squares += 1;
        } else if text == "]" {
            squares -= 1;
        } else if text == ";" && squares == 0 {
            let next = next_significant(tokens, i + 1);
            if next >= tokens.len || tokens[next].text != "}" {
                return -1;
            }
        }
        i = next_significant(tokens, i + 1);
    }
    return -1;
}

fn write_source_newline(w: Writer&, tokens: lexer::Token[:], i: i64, generic: bool[:]) {
    let token = tokens[i];
    if token.kind == lexer::NEWLINE {
        w.source_newlines += 1;
        if !w.line_start {
            let next = next_significant(tokens, i + 1);
            if next >= tokens.len || tokens[next].text != "else" {
                newline(w);
            }
        } else if w.source_newlines >= 2 {
            blank_line(w);
        }
        w.extra_indent = operator_continuation(tokens, i + 1, generic, w.square_depth);
    }
}

fn write_brace(w: Writer&, tokens: lexer::Token[:], i: i64) -> bool {
    let token = tokens[i];
    if token.text == "{" && token.kind == lexer::PUNCTUATION {
        if !w.line_start {
            space(w);
        }
        write_char(w, '{');
        var context = block_context(tokens, i);
        if w.preserve_single_item_blocks && context == BLOCK_STATEMENT
            && inline_block_end(tokens, i, w.compact_empty_blocks) > i + 1 {
            context = BLOCK_INLINE;
        }
        push_delimiter(w, '{', context);
        if context == BLOCK_INLINE {
            space(w);
        } else {
            newline(w);
        }
        return true;
    }

    if token.text == "}" && token.kind == lexer::PUNCTUATION {
        let previous = w.previous_index;
        if w.compact_empty_blocks && previous >= 0
            && tokens[previous].kind == lexer::PUNCTUATION && tokens[previous].text == "{" {
            while w.output.len > 0 && w.output[w.output.len - 1] == '\n' {
                w.output.pop();
            }
            w.line_start = false;
        } else if in_inline_block(w) {
            space(w);
        } else if !w.line_start {
            newline(w);
        }
        write_char(w, '}');
        advance_indentation(w.nesting, '}', w.line_indent);
        let next = next_significant(tokens, i + 1);
        let closes_inline_parent = next < tokens.len && tokens[next].text == "}" && in_inline_block(w);
        if !has_trailing_comment(tokens, i) && (next >= tokens.len
            || (!continues_after_brace(tokens[next].text) && !closes_inline_parent)) {
            newline(w);
        }
        return true;
    }
    return false;
}

fn write_delimiter(w: Writer&, tokens: lexer::Token[:], i: i64, marks: bool[:]) -> bool {
    let token = tokens[i];
    if token.text == "(" || token.text == "[" {
        if needs_space(tokens, w.previous_index, i, marks) {
            space(w);
        }
        write_raw(w, token.text);
        if token.text == "[" {
            w.square_depth += 1;
            push_delimiter(w, '[', 0);
        } else {
            push_delimiter(w, '(', 0);
        }
        return true;
    }

    if token.text == ")" || token.text == "]" {
        write_raw(w, token.text);
        advance_indentation(w.nesting, token.text[0], w.line_indent);
        if token.text == "]" && w.square_depth > 0 {
            w.square_depth -= 1;
        }
        return true;
    }
    return false;
}

fn write_separator(w: Writer&, tokens: lexer::Token[:], i: i64) -> bool {
    let token = tokens[i];
    if token.text == ";" {
        write_char(w, ';');
        if in_inline_block(w) || (w.nesting.count > 0 && w.nesting.delimiters[w.nesting.count - 1] == '[') {
            space(w);
        } else if !has_trailing_comment(tokens, i) {
            newline(w);
        }
        return true;
    }

    if token.text == "," {
        write_char(w, ',');
        let top = w.nesting.count - 1;
        let in_layout_block = top >= 0 && w.nesting.delimiters[top] == '{'
            && w.block_contexts[top] == BLOCK_LAYOUT;
        if in_layout_block && !in_generic_arguments(w, i) && i != w.loop_binding_comma
            && !has_trailing_comment(tokens, i) {
            newline(w);
        } else {
            space(w);
        }
        return true;
    }

    if token.text == ":" {
        write_char(w, ':');
        if w.nesting.count == 0 || w.nesting.delimiters[w.nesting.count - 1] != '[' {
            space(w);
        }
        return true;
    }

    if token.text == "." || token.text == "::" {
        if token.text == "." && w.previous_index >= 0 && tokens[w.previous_index].text == "import" {
            space(w);
        }
        write_raw(w, token.text);
        return true;
    }
    return false;
}

fn write_token(w: Writer&, tokens: lexer::Token[:], i: i64, marks: bool[:]) {
    let token = tokens[i];
    if token.kind == lexer::COMMENT {
        if !w.line_start {
            space(w);
        }
        write_raw(w, token.text);
        if token.text.starts_with("//") {
            newline(w);
        }
        return;
    }
    if token.text == "for" {
        w.loop_binding_comma = find_loop_binding_comma(tokens, i, marks);
    }
    if !w.line_start && w.previous_index >= 0 && requires_token_gap(tokens, w.previous_index, i) {
        space(w);
    }
    if write_brace(w, tokens, i) || write_delimiter(w, tokens, i, marks)
        || write_separator(w, tokens, i) {
        return;
    }
    if marks[i] {
        if token.text == "<" && i > w.generic_end {
            w.generic_end = generic_close(tokens, i);
            w.generic_delimiter_count = w.nesting.count;
        }
        if needs_space(tokens, w.previous_index, i, marks) {
            space(w);
        }
        write_raw(w, token.text);
        return;
    }

    if token.kind == lexer::OPERATOR {
        if token.text == "?" || token.text == "++" || token.text == "--" {
            write_raw(w, token.text);
        } else if token.text == "&" && is_type_reference(tokens, i) {
            write_raw(w, token.text);
        } else if is_array_bound(tokens, i, w.square_depth) {
            write_raw(w, token.text);
        } else if token.text == "!" || token.text == "~" || is_unary(tokens, i) {
            if needs_space(tokens, w.previous_index, i, marks) {
                space(w);
            }
            write_raw(w, token.text);
        } else {
            if !w.line_start {
                space(w);
            }
            write_raw(w, token.text);
            space(w);
        }
        return;
    }
    if needs_space(tokens, w.previous_index, i, marks) {
        space(w);
    }
    write_raw(w, token.text);
}

fn format_source(source: const u8[:], config: FormatConfig) -> u8[>..] {
    let import_source = format_imports(source);
    let tokens = lexer::lex(import_source);
    let marks = generic_angles(tokens);
    let function_breaks = function_declaration_breaks(tokens);
    var w = writer(config);
    for i in tokens.len {
        if function_breaks[i] {
            blank_line(w);
        }
        if tokens[i].kind == lexer::NEWLINE {
            write_source_newline(w, tokens, i, marks);
            continue;
        }
        w.source_newlines = 0;
        write_token(w, tokens, i, marks);
        w.previous_index = i;
    }
    if config.final_newline && w.output.len > 0 && w.output[w.output.len - 1] != '\n' {
        w.output.push('\n');
    }
    return copy(w.output);
}
