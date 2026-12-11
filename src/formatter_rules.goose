// Token-context helpers shared by Goose formatting and lint rules.
namespace formatter;

import lexer;

let BLOCK_STATEMENT: i32 = 1;
let BLOCK_LAYOUT: i32 = 2;
let BLOCK_INLINE: i32 = 3;

struct Indentation {
    delimiters: u8[256] = [0; 256],
    opening_indents: i64[256] = [0; 256],
    closing_indents: i64[256] = [0; 256],
    count: i64 = 0,
}

fn opening_delimiter(close: u8) -> u8 {
    if close == '}' { return '{'; }
    if close == ')' { return '('; }
    if close == ']' { return '['; }
    return 0;
}

fn advance_indentation(state: Indentation&, delimiter: u8, line_indent: i64, closing_indent: i64 = -1) {
    if delimiter == '{' || delimiter == '(' || delimiter == '[' {
        if state.count < state.delimiters.len {
            state.delimiters[state.count] = delimiter;
            state.opening_indents[state.count] = line_indent;
            state.closing_indents[state.count] = if closing_indent >= 0 { closing_indent } else { line_indent };
            state.count += 1;
        }
    } else if state.count > 0 && opening_delimiter(delimiter) == state.delimiters[state.count - 1] {
        state.count -= 1;
    }
}

fn indent_level(state: Indentation&, first: u8, extra: bool) -> i64 {
    var index = state.count - 1;
    if index >= 0 && opening_delimiter(first) == state.delimiters[index] {
        if first == '}' {
            return state.closing_indents[index];
        }
        index -= 1;
    }
    var base: i64 = 0;
    var continuation = extra;
    while index >= 0 {
        if state.delimiters[index] == '{' {
            base = state.opening_indents[index] + 1;
            break;
        }
        continuation = true;
        index -= 1;
    }
    return base + (if continuation { 1 } else { 0 });
}

fn closing_block_indent(state: Indentation&, context: i32, line_indent: i64, continued: bool) -> i64 {
    if continued && context == BLOCK_STATEMENT {
        let statement_indent = indent_level(state, '{', false);
        if statement_indent < line_indent { return statement_indent; }
    }
    return line_indent;
}

fn previous_significant(tokens: lexer::Token[:], index: i64) -> i64 {
    var i = index - 1;
    while i >= 0 && (tokens[i].kind == lexer::NEWLINE || tokens[i].kind == lexer::COMMENT) {
        i -= 1;
    }
    return i;
}

fn next_significant(tokens: lexer::Token[:], index: i64) -> i64 {
    var i = index;
    while i < tokens.len && (tokens[i].kind == lexer::NEWLINE || tokens[i].kind == lexer::COMMENT) {
        i += 1;
    }
    return i;
}

fn has_trailing_comment(tokens: lexer::Token[:], index: i64) -> bool {
    return index + 1 < tokens.len && tokens[index + 1].kind == lexer::COMMENT
        && tokens[index + 1].line == tokens[index].end_line;
}

fn is_function_modifier(text: const u8[:]) -> bool {
    return text == "extern" || text == "export" || text == "recursive"
        || text == "checkfree" || text == "simd" || text == "inline"
        || text == "thread_fn" || text == "deprecated" || text == "trusted"
        || text == "coro";
}

fn is_type_reference(tokens: lexer::Token[:], index: i64) -> bool {
    if index == 0 {
        return false;
    }
    var back = index - 1;
    while back >= 0 && index - back <= 12 {
        let text = tokens[back].text;
        if text == ":" || text == "->" || text == "<" || text == "type" {
            return true;
        }
        if text == "=" && back >= 2 && tokens[back - 2].text == "type" {
            return true;
        }
        if text == "=" || text == ".=" || text == ";" || text == "{"
            || text == "}" || text == "return" || text == "=>"
            || text == "(" || text == ")" || text == "," || text == "for"
            || text == "in" {
            return false;
        }
        back -= 1;
    }
    return false;
}

fn is_array_bound(tokens: lexer::Token[:], index: i64, square_depth: i64) -> bool {
    let text = tokens[index].text;
    if text == ".." || text == "..=" {
        return true;
    }
    if square_depth == 0 {
        return false;
    }
    if text == ">" && index + 1 < tokens.len && tokens[index + 1].text == ".." {
        return true;
    }
    if text == "<" && index > 0 && tokens[index - 1].text == ".." {
        return true;
    }
    return false;
}

fn generic_close(tokens: lexer::Token[:], i: i64) -> i64 {
    var depth: i64 = 1;
    var j = i + 1;
    while j < tokens.len {
        if tokens[j].kind == lexer::NEWLINE || tokens[j].kind == lexer::COMMENT {
            j += 1;
            continue;
        }
        if tokens[j].text == "<" {
            depth += 1;
        }
        if tokens[j].text == ">" || tokens[j].text == ">>" {
            depth -= if tokens[j].text == ">>" {
                2
            } else {
                1
            };
            if depth <= 0 {
                return j;
            }
        }
        if depth == 1 && (tokens[j].text == ";" || tokens[j].text == "{" || tokens[j].text == "}") {
            break;
        }
        j += 1;
    }
    return -1;
}

fn generic_angles(tokens: lexer::Token[:]) -> bool[>..] {
    var marks: bool[>..] = [];
    for _ in tokens.len {
        marks.push(false);
    }
    for i in tokens.len {
        if tokens[i].text != "<" {
            continue;
        }
        let before = previous_significant(tokens, i);
        if before < 0 {
            continue;
        }

        var specialization = false;
        if tokens[before].text == "for" {
            let before_for = previous_significant(tokens, before);
            specialization = before_for >= 0 && tokens[before_for].text == "const";
        }
        let before_name = previous_significant(tokens, before);
        let declaration = before_name >= 0 && (tokens[before_name].text == "fn"
            || tokens[before_name].text == "struct" || tokens[before_name].text == "enum");
        if !specialization && !declaration && !is_type_reference(tokens, i)
            && tokens[before].text != "&" && tokens[before].end != tokens[i].start {
            continue;
        }
        if tokens[before].kind != lexer::IDENT && tokens[before].text != "&"
            && tokens[before].text != ">" && tokens[before].text != "]" {
            continue;
        }

        let close = generic_close(tokens, i);
        if close < 0 {
            continue;
        }
        let next = next_significant(tokens, close + 1);
        let followed_by_in = specialization && next < tokens.len && tokens[next].text == "in";
        if followed_by_in || next >= tokens.len || tokens[next].kind == lexer::NEWLINE
            || tokens[next].text == "(" || tokens[next].text == "{" || tokens[next].text == "}"
            || tokens[next].text == ";" || tokens[next].text == "." || tokens[next].text == ")"
            || tokens[next].text == "," || tokens[next].text == "]" || tokens[next].text == "["
            || tokens[next].text == "&" || tokens[next].text == "?" || tokens[next].text == "=" {
            marks[i] = true;
            marks[close] = true;
        }
    }
    return marks;
}

fn is_unary_context(tokens: lexer::Token[:], index: i64) -> bool {
    let text = tokens[index].text;
    if text == "!" || text == "~" {
        return true;
    }
    if text != "+" && text != "-" && text != "*" && text != "&" && text != "^" {
        return false;
    }
    let before = previous_significant(tokens, index);
    if before < 0 {
        return true;
    }
    let previous = tokens[before];
    if text == "&" {
        if previous.text == "{" || previous.text == ";" || previous.text == "for"
            || previous.text == "in" || previous.text == "return" || previous.text == "="
            || previous.text == ".=" || previous.text == "("
            || previous.text == "[" || previous.text == "," || previous.text == ":"
            || previous.text == "=>" || previous.text == "&&" || previous.text == "||"
            || previous.text == "!" || previous.text == "~" || previous.text == "+"
            || previous.text == "-" || previous.text == "*" || previous.text == "/"
            || previous.text == "==" || previous.text == "!=" || previous.text == ".=="
            || previous.text == ".!=" || previous.text == "if"
            || previous.text == "while" || previous.text == "guard" || previous.text == "match" {
            return true;
        }
        let after = next_significant(tokens, index + 1);
        let after_value = next_significant(tokens, after + 1);
        return previous.kind == lexer::IDENT && after < tokens.len
            && tokens[after].kind == lexer::IDENT
            && after_value < tokens.len && tokens[after_value].text == "=>";
    }
    if text == "^" {
        return previous.text == "[" || previous.text == ".." || previous.text == "..=";
    }
    return previous.text == "(" || previous.text == "[" || previous.text == "{"
        || previous.text == "," || previous.text == ":" || previous.text == "="
        || previous.text == ".=" || previous.text == "+" || previous.text == "-"
        || previous.text == "*" || previous.text == "/" || previous.text == "%"
        || previous.text == "==" || previous.text == "!=" || previous.text == "&&"
        || previous.text == "||" || previous.text == "=>" || previous.text == "->"
        || previous.text == "return" || previous.text == "in";
}

fn find_loop_binding_comma(tokens: lexer::Token[:], keyword: i64, generic: bool[:]) -> i64 {
    var binding = next_significant(tokens, keyword + 1);
    if binding < tokens.len && tokens[binding].text == "&" {
        binding = next_significant(tokens, binding + 1);
    }
    if binding >= tokens.len || tokens[binding].kind != lexer::IDENT {
        return -1;
    }
    var index = next_significant(tokens, binding + 1);
    if index < tokens.len && tokens[index].text == ":" {
        index = next_significant(tokens, index + 1);
        var depth: i64 = 0;
        while index < tokens.len {
            let text = tokens[index].text;
            if text == "<" && generic[index] {
                index = generic_close(tokens, index);
            } else if text == "(" || text == "[" {
                depth += 1;
            } else if text == ")" || text == "]" {
                if depth == 0 { return -1; }
                depth -= 1;
            } else if depth == 0 && (text == "," || text == "in" || text == "{" || text == "}" || text == ";") {
                break;
            }
            index = next_significant(tokens, index + 1);
        }
    }
    return if index < tokens.len && tokens[index].text == "," { index } else { -1 };
}

fn block_context(tokens: lexer::Token[:], open_index: i64) -> i32 {
    var nested_braces: i64 = 0;
    var parens: i64 = 0;
    var squares: i64 = 0;
    var i = open_index - 1;
    while i >= 0 {
        let token = tokens[i];
        let text = token.text;
        if token.kind == lexer::NEWLINE || token.kind == lexer::COMMENT {
            i -= 1;
            continue;
        }
        if text == "}" {
            nested_braces += 1;
        } else if text == "{" {
            if nested_braces == 0 {
                break;
            }
            nested_braces -= 1;
            if nested_braces == 0 {
                break;
            }
        } else if text == ")" {
            parens += 1;
        } else if text == "(" && parens > 0 {
            parens -= 1;
        } else if text == "]" {
            squares += 1;
        } else if text == "[" && squares > 0 {
            squares -= 1;
        }

        if nested_braces == 0 && parens == 0 && squares == 0 {
            if text == "=>" {
                return BLOCK_STATEMENT;
            }
            if text == "if" || text == "else" || text == "while" || text == "for"
                || text == "loop" || text == "guard" || text == "block" || text == "fn"
                || is_function_modifier(text) {
                return BLOCK_STATEMENT;
            }
            if text == "match" || text == "struct" || text == "enum" {
                return BLOCK_LAYOUT;
            }
            if text == ";" {
                break;
            }
        }
        i -= 1;
    }
    return BLOCK_LAYOUT;
}

fn function_declaration_start(tokens: lexer::Token[:], index: i64) -> i64 {
    var start = index;
    var previous = previous_significant(tokens, start);
    while previous >= 0 {
        if is_function_modifier(tokens[previous].text) {
            start = previous;
        } else if tokens[previous].kind == lexer::STRING {
            let modifier = previous_significant(tokens, previous);
            if modifier < 0 || (tokens[modifier].text != "extern"
                && tokens[modifier].text != "export" && tokens[modifier].text != "deprecated") {
                break;
            }
            start = modifier;
        } else {
            break;
        }
        previous = previous_significant(tokens, start);
    }
    var probe = start - 1;
    while probe >= 0 {
        while probe >= 0 && tokens[probe].kind == lexer::NEWLINE {
            probe -= 1;
        }
        if probe < 0 || tokens[probe].kind != lexer::COMMENT {
            break;
        }
        let before = previous_significant(tokens, probe);
        if before >= 0 && tokens[before].end_line == tokens[probe].line {
            break;
        }
        start = probe;
        probe -= 1;
    }
    return start;
}

fn function_declaration_breaks_all(tokens: lexer::Token[:]) -> bool[>..] {
    var breaks: bool[>..] = [];
    for _ in tokens.len {
        breaks.push(false);
    }
    var seen: bool[>..<] = [false];
    for i in tokens.len {
        let token = tokens[i];
        let next = next_significant(tokens, i + 1);
        if token.kind == lexer::IDENT && token.text == "fn" && next < tokens.len
            && (tokens[next].kind == lexer::IDENT || tokens[next].text == "::") {
            if seen[seen.len - 1] {
                breaks[function_declaration_start(tokens, i)] = true;
            }
            seen[seen.len - 1] = true;
        }
        if token.text == "{" {
            seen.push(false);
        } else if token.text == "}" && seen.len > 1 {
            seen.pop();
        }
    }
    return breaks;
}

fn requires_token_gap(tokens: lexer::Token[:], previous_index: i64, current_index: i64) -> bool {
    let previous = tokens[previous_index];
    let current = tokens[current_index];
    if current.text == "." && previous.kind == lexer::NUMBER && current_index + 1 < tokens.len {
        let number = previous.text;
        return (number.starts_with("0x") || number.starts_with("0X"))
            && find(number, "p") < 0 && find(number, "P") < 0
            && lexer::hexadecimal_digit(tokens[current_index + 1].text[0]);
    }
    if previous.end == current.start || (previous.kind != lexer::OPERATOR && previous.text != "."
        && previous.text != ":") || (current.kind != lexer::OPERATOR && current.text != "." && current.text != ":") {
        return false;
    }
    let joined = str(previous.text, current.text);
    return lexer::operator_at(joined, 0).len > previous.text.len || joined == "//" || joined == "/*";
}

fn needs_space(tokens: lexer::Token[:], previous_index: i64, current_index: i64, marks: bool[:]) -> bool {
    if previous_index < 0 {
        return false;
    }
    let p = tokens[previous_index];
    let current = tokens[current_index];
    let c = current.text;
    if c == "<" && marks[current_index] && p.text == "for" {
        let before_for = previous_significant(tokens, previous_index);
        if before_for >= 0 && tokens[before_for].text == "const" {
            return true;
        }
    }
    if marks[previous_index] && (p.text == ">" || p.text == ">>") && c == "in" {
        return true;
    }
    if p.text == "!" {
        let before = previous_significant(tokens, previous_index);
        if before >= 0 && tokens[before].text == "as" {
            return true;
        }
    }
    if marks[previous_index] || marks[current_index] {
        return false;
    }
    if is_unary(tokens, current_index) {
        if is_unary(tokens, previous_index) {
            return false;
        }
        if c == "&" && p.kind == lexer::IDENT {
            return true;
        }
        if c == "!" && (p.text == "assert" || p.text == "const") {
            return true;
        }
        return p.kind == lexer::IDENT && (p.text == "return" || p.text == "for"
            || p.text == "in" || p.text == "if" || p.text == "while"
            || p.text == "guard" || p.text == "match" || p.text == "else");
    }
    return ordinary_space(tokens, previous_index, current_index);
}

fn ordinary_space(tokens: lexer::Token[:], previous_index: i64, current_index: i64) -> bool {
    let p = tokens[previous_index];
    let current = tokens[current_index];
    let c = current.text;
    if c == "," || c == ";" || c == ")" || c == "]" || c == "."
        || c == "::" || c == "?" || c == ":" {
        return false;
    }
    if p.text == "(" || p.text == "[" || p.text == "." || p.text == "::" {
        return false;
    }
    if (p.text == ")" || p.text == "]") && current.kind == lexer::IDENT {
        return true;
    }
    if c == "{" {
        return true;
    }
    if p.text == "," || p.text == ":" {
        return true;
    }
    if c == "(" {
        return p.kind == lexer::IDENT && (p.text == "return" || p.text == "if"
            || p.text == "while" || p.text == "for" || p.text == "guard" || p.text == "match"
            || p.text == "yield" || p.text == "as");
    }
    if c == "[" {
        if p.kind == lexer::IDENT && (p.text == "return" || p.text == "break") {
            return true;
        }
        if is_binary_operator(p.text) {
            return true;
        }
        return false;
    }
    if is_unary(tokens, previous_index) {
        return false;
    }
    if is_binary_operator(p.text) {
        return true;
    }
    if p.text == "!" || p.text == "~" {
        return false;
    }
    if p.kind == lexer::COMMENT {
        return true;
    }
    if p.text == "}" && current.text == "else" {
        return true;
    }
    if is_binary_operator(c) {
        return false;
    }
    if p.kind == lexer::IDENT && (p.text == "return" || p.text == "break"
        || p.text == "if" || p.text == "while" || p.text == "for"
        || p.text == "guard" || p.text == "match" || p.text == "in"
        || p.text == "from" || p.text == "else" || p.text == "fn"
        || p.text == "struct" || p.text == "enum" || p.text == "namespace"
        || p.text == "import" || p.text == "type" || p.text == "let"
        || p.text == "var" || p.text == "const" || p.text == "recursive"
        || p.text == "extern" || p.text == "export" || p.text == "checkfree"
        || p.text == "simd" || p.text == "inline" || p.text == "thread_fn"
        || p.text == "reusable") {
        return true;
    }
    return (p.kind == lexer::IDENT || p.kind == lexer::NUMBER || p.kind == lexer::STRING
        || p.kind == lexer::CHARACTER) && (current.kind == lexer::IDENT
        || current.kind == lexer::NUMBER || current.kind == lexer::STRING
        || current.kind == lexer::CHARACTER);
}
