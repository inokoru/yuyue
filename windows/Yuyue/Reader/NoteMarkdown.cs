using System.Text;
using System.Text.RegularExpressions;

namespace Yuyue.Reader;

/// <summary>
/// Full CommonMark + GFM + reading-note Markdown parser (headings H1–H6 &amp; Setext, paragraphs with soft breaks,
/// nested unordered/ordered/task lists, nested blockquotes &amp; callouts, fenced code blocks, GFM tables with
/// alignment, horizontal rules, footnotes, and recursive inline formatting including CJK-safe bold/italic/bold-italic,
/// strikethrough, <c>==highlight==</c>, inline code, links, autolinks, images, escapes, and lightweight inline HTML)
/// plus smart list/quote editor Enter &amp; Tab helpers. Pure C# with zero WinUI dependencies for direct unit testing.
/// </summary>
public static class NoteMarkdown
{
    public enum ListKind
    {
        Unordered,
        Ordered,
        Task,
    }

    public enum TableAlign
    {
        Left,
        Center,
        Right,
    }

    public abstract record Inline;
    public sealed record TextInline(string Value) : Inline;
    public sealed record StrongInline(IReadOnlyList<Inline> Children) : Inline;
    public sealed record EmphasisInline(IReadOnlyList<Inline> Children) : Inline;
    public sealed record StrikeInline(IReadOnlyList<Inline> Children) : Inline;
    public sealed record HighlightInline(IReadOnlyList<Inline> Children) : Inline;
    public sealed record UnderlineInline(IReadOnlyList<Inline> Children) : Inline;
    public sealed record CodeSpanInline(string Code) : Inline;
    public sealed record LinkInline(IReadOnlyList<Inline> Label, string Url) : Inline;
    public sealed record ImageInline(string Alt, string Url) : Inline;
    public sealed record FootnoteRefInline(string Label) : Inline;
    public sealed record SuperInline(string Value) : Inline;
    public sealed record SubInline(string Value) : Inline;
    public sealed record SoftBreakInline() : Inline;

    public abstract record Block;
    public sealed record HeadingBlock(int Level, IReadOnlyList<Inline> Inlines) : Block;
    public sealed record ParagraphBlock(IReadOnlyList<Inline> Inlines) : Block;
    public sealed record ListItemBlock(ListKind Kind, int IndentLevel, string Marker, bool? Checked, IReadOnlyList<Inline> Inlines) : Block;
    public sealed record BlockQuoteBlock(IReadOnlyList<Block> Children, string? CalloutType = null, string? CalloutTitle = null) : Block;
    public sealed record CodeBlock(string? Language, string Code) : Block;
    public sealed record TableBlock(
        IReadOnlyList<TableAlign> Alignments,
        IReadOnlyList<IReadOnlyList<Inline>> Headers,
        IReadOnlyList<IReadOnlyList<IReadOnlyList<Inline>>> Rows) : Block;
    public sealed record HorizontalRuleBlock() : Block;
    public sealed record FootnoteDefBlock(string Label, IReadOnlyList<Inline> Inlines) : Block;

    public sealed record EditResult(string Text, int SelectionStart, int SelectionLength);

    private static readonly Regex AtxHeadingRx = new(@"^[ ]{0,3}(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$", RegexOptions.Compiled);
    private static readonly Regex SetextH1Rx = new(@"^[ ]{0,3}={2,}[ \t]*$", RegexOptions.Compiled);
    private static readonly Regex SetextH2Rx = new(@"^[ ]{0,3}-{2,}[ \t]*$", RegexOptions.Compiled);
    private static readonly Regex HrRx = new(@"^[ ]{0,3}(?:(\*[ \t]*){3,}|(-[ \t]*){3,}|(_[ \t]*){3,})$", RegexOptions.Compiled);
    private static readonly Regex FenceOpenRx = new(@"^[ ]{0,3}(`{3,}|~{3,})[ \t]*([^\s`~]*).*$", RegexOptions.Compiled);
    private static readonly Regex TaskListRx = new(@"^([ \t]*)[-*+•][ \t]+\[([ xX])\][ \t]+(.*)$", RegexOptions.Compiled);
    private static readonly Regex UnorderedListRx = new(@"^([ \t]*)[-*+•][ \t]+(.*)$", RegexOptions.Compiled);
    private static readonly Regex OrderedListRx = new(@"^([ \t]*)(\d+)(?:([.)])[ \t]+|(、)[ \t]*)(.*)$", RegexOptions.Compiled);
    private static readonly Regex QuoteRx = new(@"^[ ]{0,3}>[ ]?(.*)$", RegexOptions.Compiled);
    private static readonly Regex CalloutRx = new(@"^\[!([A-Za-z]+)\][ \t]*(.*)$", RegexOptions.Compiled);
    private static readonly Regex FootnoteDefRx = new(@"^[ ]{0,3}\[\^([^\]]+)\]:[ \t]*(.*)$", RegexOptions.Compiled);
    private static readonly Regex TableDelimCellRx = new(@"^:?-{1,}:?$", RegexOptions.Compiled);

    private static readonly Regex EditorTaskRx = new(@"^([ \t]*)([-*+])[ \t]+\[([ xX])\]([ \t]+)(.*)$", RegexOptions.Compiled);
    private static readonly Regex EditorBulletRx = new(@"^([ \t]*)([-*+•])([ \t]+)(.*)$", RegexOptions.Compiled);
    private static readonly Regex EditorOrderedRx = new(@"^([ \t]*)(\d+)([.)])([ \t]+)(.*)$", RegexOptions.Compiled);
    private static readonly Regex EditorCjkOrderedRx = new(@"^([ \t]*)(\d+)(、)([ \t]*)(.*)$", RegexOptions.Compiled);
    private static readonly Regex EditorQuoteRx = new(@"^([ \t]*)(>+[ ]?)(.*)$", RegexOptions.Compiled);
    private static readonly Regex AnyListLineRx = new(@"^[ \t]*(?:[-*+•][ \t]+|\d+(?:[.)][ \t]+|、))", RegexOptions.Compiled);

    private static readonly Regex BareUrlRx = new(@"\Ghttps?://[^\s<>()""'，。；：！？、】）》]+", RegexOptions.Compiled);
    private static readonly Regex HtmlTagRx = new(@"\G<(br\s*/?|u|mark|sup|sub|s|del|b|strong|i|em|code)>", RegexOptions.IgnoreCase | RegexOptions.Compiled);

    public static string NormalizeNewlines(string? raw)
    {
        if (string.IsNullOrEmpty(raw)) return "";
        return raw.Contains('\r') ? raw.Replace("\r\n", "\n").Replace('\r', '\n') : raw;
    }

    public static IReadOnlyList<Block> Parse(string? rawText)
    {
        string normalized = NormalizeNewlines(rawText);
        if (string.IsNullOrWhiteSpace(normalized)) return [];
        string[] lines = normalized.Split('\n');
        return ParseLines(lines, 0, lines.Length, depth: 0);
    }

    public static IReadOnlyList<Inline> ParseInlines(string text)
    {
        if (string.IsNullOrEmpty(text)) return [];
        var list = new List<Inline>();
        ParseInlineCore(text, 0, text.Length, list, depth: 0);
        return list;
    }

    /// <summary>Checks whether a URL is safe to open externally (http/https/mailto only).</summary>
    public static bool IsSafeLinkUri(string? url, out Uri? uri)
    {
        uri = null;
        if (string.IsNullOrWhiteSpace(url)) return false;
        if (!Uri.TryCreate(url.Trim(), UriKind.Absolute, out var parsed)) return false;
        if (parsed.Scheme is "http" or "https" or "mailto")
        {
            uri = parsed;
            return true;
        }
        return false;
    }

    private static IReadOnlyList<Block> ParseLines(string[] lines, int start, int end, int depth)
    {
        var blocks = new List<Block>();
        int i = start;

        while (i < end)
        {
            string line = lines[i];

            // Skip blank lines
            if (string.IsNullOrWhiteSpace(line))
            {
                i++;
                continue;
            }

            // 1. Fenced code block (``` or ~~~)
            var fm = FenceOpenRx.Match(line);
            if (fm.Success)
            {
                string fence = fm.Groups[1].Value;
                char fenceChar = fence[0];
                int fenceLen = fence.Length;
                string? lang = string.IsNullOrWhiteSpace(fm.Groups[2].Value) ? null : fm.Groups[2].Value.Trim();
                var codeSb = new StringBuilder();
                i++;
                while (i < end)
                {
                    string cur = lines[i];
                    string trimmedEnd = cur.TrimEnd(' ', '\t');
                    string trimmedStart = trimmedEnd.TrimStart(' ');
                    int leadingSpaces = trimmedEnd.Length - trimmedStart.Length;
                    if (leadingSpaces <= 3 && trimmedStart.Length >= fenceLen && trimmedStart.All(c => c == fenceChar))
                    {
                        i++;
                        break;
                    }
                    if (codeSb.Length > 0) codeSb.Append('\n');
                    codeSb.Append(cur);
                    i++;
                }
                blocks.Add(new CodeBlock(lang, codeSb.ToString()));
                continue;
            }

            // 2. ATX Heading (# ... ######)
            var hm = AtxHeadingRx.Match(line);
            if (hm.Success)
            {
                int level = hm.Groups[1].Value.Length;
                string content = hm.Groups[2].Success ? hm.Groups[2].Value.Trim() : "";
                if (!string.IsNullOrEmpty(content))
                    blocks.Add(new HeadingBlock(level, ParseInlines(content)));
                i++;
                continue;
            }

            // 3. Blockquote (> ...), with recursive nested block parsing & optional [!callout]
            if (QuoteRx.IsMatch(line))
            {
                var quoteLines = new List<string>();
                while (i < end)
                {
                    var qm = QuoteRx.Match(lines[i]);
                    if (!qm.Success) break;
                    quoteLines.Add(qm.Groups[1].Value);
                    i++;
                }
                string? calloutType = null;
                string? calloutTitle = null;
                int bodyStart = 0;
                if (quoteLines.Count > 0)
                {
                    var cm = CalloutRx.Match(quoteLines[0].Trim());
                    if (cm.Success)
                    {
                        calloutType = cm.Groups[1].Value.ToUpperInvariant();
                        calloutTitle = string.IsNullOrWhiteSpace(cm.Groups[2].Value) ? null : cm.Groups[2].Value.Trim();
                        bodyStart = 1;
                    }
                }
                var innerArr = bodyStart == 0 ? quoteLines.ToArray() : quoteLines.Skip(bodyStart).ToArray();
                IReadOnlyList<Block> innerBlocks = depth < 4 && innerArr.Length > 0
                    ? ParseLines(innerArr, 0, innerArr.Length, depth + 1)
                    : innerArr.Where(l => !string.IsNullOrWhiteSpace(l))
                        .Select(l => (Block)new ParagraphBlock(ParseInlines(l)))
                        .ToList();
                blocks.Add(new BlockQuoteBlock(innerBlocks, calloutType, calloutTitle));
                continue;
            }

            // 4. GFM Pipe Table (header row + delimiter row)
            if (i + 1 < end && TryParseTableDelimiter(lines[i + 1], out var aligns))
            {
                var headerCells = SplitTableRow(line);
                if (headerCells.Count >= 1 && (line.Contains('|') || headerCells.Count == aligns.Count))
                {
                    int colCount = Math.Max(aligns.Count, headerCells.Count);
                    var normalizedAligns = new List<TableAlign>(colCount);
                    for (int c = 0; c < colCount; c++)
                        normalizedAligns.Add(c < aligns.Count ? aligns[c] : TableAlign.Left);

                    var headers = new List<IReadOnlyList<Inline>>(colCount);
                    for (int c = 0; c < colCount; c++)
                        headers.Add(ParseInlines(c < headerCells.Count ? headerCells[c] : ""));

                    var rows = new List<IReadOnlyList<IReadOnlyList<Inline>>>();
                    i += 2;
                    while (i < end && !string.IsNullOrWhiteSpace(lines[i]) && lines[i].Contains('|') && !IsBlockOpener(lines[i]))
                    {
                        var cells = SplitTableRow(lines[i]);
                        var parsedRow = new List<IReadOnlyList<Inline>>(colCount);
                        for (int c = 0; c < colCount; c++)
                            parsedRow.Add(ParseInlines(c < cells.Count ? cells[c] : ""));
                        rows.Add(parsedRow);
                        i++;
                    }
                    blocks.Add(new TableBlock(normalizedAligns, headers, rows));
                    continue;
                }
            }

            // 5. Horizontal rule (---, ***, ___) — must come before unordered list (`- - -`)
            if (HrRx.IsMatch(line))
            {
                blocks.Add(new HorizontalRuleBlock());
                i++;
                continue;
            }

            // 6. Footnote definition ([^1]: ...)
            var fnm = FootnoteDefRx.Match(line);
            if (fnm.Success)
            {
                string label = fnm.Groups[1].Value.Trim();
                var body = new StringBuilder(fnm.Groups[2].Value.Trim());
                i++;
                while (i < end && !string.IsNullOrWhiteSpace(lines[i]) && (lines[i].StartsWith("  ") || lines[i].StartsWith("\t")) && !IsBlockOpener(lines[i]))
                {
                    body.Append('\n').Append(lines[i].Trim());
                    i++;
                }
                blocks.Add(new FootnoteDefBlock(label, ParseParagraphInlines(body.ToString())));
                continue;
            }

            // 7. Task list (- [ ] / - [x]), Unordered list (- / * / + / •), Ordered list (1. / 1) / 1、)
            if (TryMatchListItem(line, out var listKind, out int indentLevel, out string marker, out bool? isChecked, out string itemBody))
            {
                var sb = new StringBuilder(itemBody);
                i++;
                // Allow indented continuation lines belonging to this list item
                while (i < end && !string.IsNullOrWhiteSpace(lines[i]) && !IsBlockOpener(lines[i]) && (lines[i].StartsWith("  ") || lines[i].StartsWith("\t")))
                {
                    sb.Append('\n').Append(lines[i].Trim());
                    i++;
                }
                blocks.Add(new ListItemBlock(listKind, indentLevel, marker, isChecked, ParseParagraphInlines(sb.ToString())));
                continue;
            }

            // 8. Setext Heading (plain line followed immediately by === or ---)
            if (i + 1 < end && (SetextH1Rx.IsMatch(lines[i + 1]) || SetextH2Rx.IsMatch(lines[i + 1])))
            {
                int level = SetextH1Rx.IsMatch(lines[i + 1]) ? 1 : 2;
                blocks.Add(new HeadingBlock(level, ParseInlines(line.Trim())));
                i += 2;
                continue;
            }

            // 9. Paragraph (consecutive non-blank, non-block-opener lines joined with SoftBreak)
            var paraLines = new List<string> { line };
            i++;
            while (i < end && !string.IsNullOrWhiteSpace(lines[i]) && !IsBlockOpener(lines[i]))
            {
                // Stop if this line starts a table or Setext heading
                if (i + 1 < end && (TryParseTableDelimiter(lines[i + 1], out _) || SetextH1Rx.IsMatch(lines[i + 1]) || SetextH2Rx.IsMatch(lines[i + 1])))
                    break;
                paraLines.Add(lines[i]);
                i++;
            }
            blocks.Add(new ParagraphBlock(ParseParagraphLines(paraLines)));
        }

        return blocks;
    }

    private static bool IsBlockOpener(string line) =>
        FenceOpenRx.IsMatch(line)
        || AtxHeadingRx.IsMatch(line)
        || QuoteRx.IsMatch(line)
        || HrRx.IsMatch(line)
        || FootnoteDefRx.IsMatch(line)
        || TaskListRx.IsMatch(line)
        || UnorderedListRx.IsMatch(line)
        || OrderedListRx.IsMatch(line);

    private static int ComputeIndentLevel(string leadingWhitespace)
    {
        int cols = 0;
        foreach (char c in leadingWhitespace)
            cols += c == '\t' ? 2 : 1;
        return Math.Clamp(cols / 2, 0, 5);
    }

    private static bool TryMatchListItem(
        string line,
        out ListKind kind,
        out int indentLevel,
        out string marker,
        out bool? isChecked,
        out string body)
    {
        var tm = TaskListRx.Match(line);
        if (tm.Success)
        {
            kind = ListKind.Task;
            indentLevel = ComputeIndentLevel(tm.Groups[1].Value);
            isChecked = tm.Groups[2].Value is "x" or "X";
            marker = isChecked.Value ? "☑" : "☐";
            body = tm.Groups[3].Value;
            return true;
        }

        var um = UnorderedListRx.Match(line);
        if (um.Success)
        {
            kind = ListKind.Unordered;
            indentLevel = ComputeIndentLevel(um.Groups[1].Value);
            isChecked = null;
            marker = indentLevel switch
            {
                0 => "•",
                1 => "◦",
                _ => "▪",
            };
            body = um.Groups[2].Value;
            return true;
        }

        var om = OrderedListRx.Match(line);
        if (om.Success)
        {
            kind = ListKind.Ordered;
            indentLevel = ComputeIndentLevel(om.Groups[1].Value);
            isChecked = null;
            string punct = om.Groups[3].Success ? om.Groups[3].Value : om.Groups[4].Value;
            marker = om.Groups[2].Value + punct;
            body = om.Groups[5].Value;
            return true;
        }

        kind = ListKind.Unordered;
        indentLevel = 0;
        marker = "";
        isChecked = null;
        body = "";
        return false;
    }

    private static bool TryParseTableDelimiter(string line, out List<TableAlign> aligns)
    {
        aligns = [];
        if (string.IsNullOrWhiteSpace(line) || !line.Contains('-')) return false;
        var cells = SplitTableRow(line);
        if (cells.Count == 0) return false;
        if (cells.Count == 1 && !line.Contains('|')) return false;

        foreach (string rawCell in cells)
        {
            string c = rawCell.Trim();
            if (!TableDelimCellRx.IsMatch(c))
            {
                aligns.Clear();
                return false;
            }
            bool left = c.StartsWith(':');
            bool right = c.EndsWith(':');
            aligns.Add((left, right) switch
            {
                (true, true) => TableAlign.Center,
                (false, true) => TableAlign.Right,
                _ => TableAlign.Left,
            });
        }
        return aligns.Count > 0;
    }

    private static List<string> SplitTableRow(string line)
    {
        string s = line.Trim();
        if (s.StartsWith('|')) s = s[1..];
        if (s.EndsWith('|') && !s.EndsWith(@"\|", StringComparison.Ordinal)) s = s[..^1];

        var cells = new List<string>();
        var cur = new StringBuilder();
        for (int i = 0; i < s.Length; i++)
        {
            if (s[i] == '\\' && i + 1 < s.Length && s[i + 1] == '|')
            {
                cur.Append('|');
                i++;
                continue;
            }
            if (s[i] == '|')
            {
                cells.Add(cur.ToString().Trim());
                cur.Clear();
                continue;
            }
            cur.Append(s[i]);
        }
        cells.Add(cur.ToString().Trim());
        return cells;
    }

    private static IReadOnlyList<Inline> ParseParagraphInlines(string text) =>
        ParseParagraphLines(text.Split('\n'));

    private static IReadOnlyList<Inline> ParseParagraphLines(IReadOnlyList<string> lines)
    {
        var output = new List<Inline>();
        for (int idx = 0; idx < lines.Count; idx++)
        {
            if (idx > 0) output.Add(new SoftBreakInline());
            string line = lines[idx];
            // Trim CommonMark trailing two-space hard break / trailing backslash break
            if (line.EndsWith("  ", StringComparison.Ordinal))
                line = line.TrimEnd(' ');
            else if (line.EndsWith('\\') && idx + 1 < lines.Count)
                line = line[..^1];
            ParseInlineCore(line, 0, line.Length, output, depth: 0);
        }
        return output;
    }

    private static void ParseInlineCore(string input, int start, int end, List<Inline> output, int depth)
    {
        if (depth > 8)
        {
            if (start < end) output.Add(new TextInline(input[start..end]));
            return;
        }

        var plain = new StringBuilder();
        void FlushPlain()
        {
            if (plain.Length > 0)
            {
                output.Add(new TextInline(plain.ToString()));
                plain.Clear();
            }
        }

        int i = start;
        while (i < end)
        {
            char ch = input[i];

            // 1. Backslash escape
            if (ch == '\\' && i + 1 < end && IsEscapable(input[i + 1]))
            {
                plain.Append(input[i + 1]);
                i += 2;
                continue;
            }

            // 2. Code span (`...` or ``...``)
            if (ch == '`')
            {
                int tickCount = 0;
                while (i + tickCount < end && input[i + tickCount] == '`') tickCount++;
                int searchFrom = i + tickCount;
                int close = FindMatchingBackticks(input, searchFrom, end, tickCount);
                if (close >= searchFrom)
                {
                    FlushPlain();
                    string code = input[searchFrom..close];
                    if (code.Length >= 2 && code[0] == ' ' && code[^1] == ' ' && !code.All(c => c == ' '))
                        code = code[1..^1];
                    output.Add(new CodeSpanInline(code));
                    i = close + tickCount;
                    continue;
                }
                plain.Append(input, i, tickCount);
                i += tickCount;
                continue;
            }

            // 3. Image `![alt](url)`
            if (ch == '!' && i + 1 < end && input[i + 1] == '[')
            {
                if (TryParseLinkOrImage(input, i + 1, end, out int labelStart, out int labelEnd, out string url, out int after))
                {
                    FlushPlain();
                    output.Add(new ImageInline(input[labelStart..labelEnd], url));
                    i = after;
                    continue;
                }
            }

            // 4. Footnote reference `[^label]` or Link `[label](url)`
            if (ch == '[')
            {
                if (i + 1 < end && input[i + 1] == '^')
                {
                    int closeBracket = input.IndexOf(']', i + 2);
                    if (closeBracket > i + 2 && closeBracket < end)
                    {
                        string fnLabel = input[(i + 2)..closeBracket].Trim();
                        if (!string.IsNullOrEmpty(fnLabel) && !fnLabel.Contains(' '))
                        {
                            FlushPlain();
                            output.Add(new FootnoteRefInline(fnLabel));
                            i = closeBracket + 1;
                            continue;
                        }
                    }
                }
                if (TryParseLinkOrImage(input, i, end, out int labelStart, out int labelEnd, out string url, out int after))
                {
                    FlushPlain();
                    var labelNodes = new List<Inline>();
                    ParseInlineCore(input, labelStart, labelEnd, labelNodes, depth + 1);
                    output.Add(new LinkInline(labelNodes, url));
                    i = after;
                    continue;
                }
            }

            // 5. Autolink `<https://...>` / `<mailto:...>` or lightweight inline HTML (`<br>`, `<u>`, `<mark>`, etc.)
            if (ch == '<')
            {
                int gt = input.IndexOf('>', i + 1);
                if (gt > i + 1 && gt < end)
                {
                    string inside = input[(i + 1)..gt];
                    if (inside.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
                        || inside.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                    {
                        if (!inside.Any(char.IsWhiteSpace))
                        {
                            FlushPlain();
                            output.Add(new LinkInline([new TextInline(inside)], inside));
                            i = gt + 1;
                            continue;
                        }
                    }
                    else if (inside.Contains('@') && !inside.Any(char.IsWhiteSpace) && inside.IndexOf('.') > inside.IndexOf('@'))
                    {
                        FlushPlain();
                        output.Add(new LinkInline([new TextInline(inside)], $"mailto:{inside}"));
                        i = gt + 1;
                        continue;
                    }
                }

                var htm = HtmlTagRx.Match(input, i);
                if (htm.Success && htm.Index == i && htm.Index + htm.Length <= end)
                {
                    string tag = htm.Groups[1].Value.ToLowerInvariant().TrimEnd('/', ' ');
                    if (tag == "br")
                    {
                        FlushPlain();
                        output.Add(new SoftBreakInline());
                        i += htm.Length;
                        continue;
                    }
                    string closeTag = $"</{tag}>";
                    int closeIdx = input.IndexOf(closeTag, i + htm.Length, end - (i + htm.Length), StringComparison.OrdinalIgnoreCase);
                    if (closeIdx >= i + htm.Length)
                    {
                        FlushPlain();
                        int innerStart = i + htm.Length;
                        if (tag == "code")
                        {
                            output.Add(new CodeSpanInline(input[innerStart..closeIdx]));
                        }
                        else if (tag == "sup")
                        {
                            output.Add(new SuperInline(input[innerStart..closeIdx]));
                        }
                        else if (tag == "sub")
                        {
                            output.Add(new SubInline(input[innerStart..closeIdx]));
                        }
                        else
                        {
                            var children = new List<Inline>();
                            ParseInlineCore(input, innerStart, closeIdx, children, depth + 1);
                            output.Add(tag switch
                            {
                                "u" => new UnderlineInline(children),
                                "mark" => new HighlightInline(children),
                                "s" or "del" => new StrikeInline(children),
                                "b" or "strong" => new StrongInline(children),
                                _ => new EmphasisInline(children),
                            });
                        }
                        i = closeIdx + closeTag.Length;
                        continue;
                    }
                }
            }

            // 6. Bare URL `https://...`
            if ((ch == 'h' || ch == 'H') && i + 7 < end)
            {
                var urlMatch = BareUrlRx.Match(input, i);
                if (urlMatch.Success && urlMatch.Index == i && urlMatch.Index + urlMatch.Length <= end)
                {
                    string url = urlMatch.Value.TrimEnd('.', ',', ';', '!', '?');
                    if (url.Length >= 10)
                    {
                        FlushPlain();
                        output.Add(new LinkInline([new TextInline(url)], url));
                        i += url.Length;
                        continue;
                    }
                }
            }

            // 7. Bold + Italic `***...***` or `___...___`
            if ((ch == '*' || ch == '_') && i + 2 < end && input[i + 1] == ch && input[i + 2] == ch)
            {
                if (ch == '_' && i > start && char.IsAsciiLetterOrDigit(input[i - 1]))
                {
                    plain.Append(ch);
                    i++;
                    continue;
                }
                string delim = ch == '*' ? "***" : "___";
                int close = FindClosingDelimiter(input, i + 3, end, delim, requireWordBoundary: ch == '_');
                if (close > i + 3)
                {
                    FlushPlain();
                    var inner = new List<Inline>();
                    ParseInlineCore(input, i + 3, close, inner, depth + 1);
                    output.Add(new StrongInline([new EmphasisInline(inner)]));
                    i = close + 3;
                    continue;
                }
            }

            // 8. Bold `**...**` or `__...__`
            if ((ch == '*' || ch == '_') && i + 1 < end && input[i + 1] == ch)
            {
                if (ch == '_' && i > start && char.IsAsciiLetterOrDigit(input[i - 1]))
                {
                    plain.Append(ch);
                    i++;
                    continue;
                }
                string delim = ch == '*' ? "**" : "__";
                int close = FindClosingDelimiter(input, i + 2, end, delim, requireWordBoundary: ch == '_');
                if (close > i + 2)
                {
                    FlushPlain();
                    var inner = new List<Inline>();
                    ParseInlineCore(input, i + 2, close, inner, depth + 1);
                    output.Add(new StrongInline(inner));
                    i = close + 2;
                    continue;
                }
            }

            // 9. Strikethrough `~~...~~`
            if (ch == '~' && i + 1 < end && input[i + 1] == '~')
            {
                int close = FindClosingDelimiter(input, i + 2, end, "~~", requireWordBoundary: false);
                if (close > i + 2)
                {
                    FlushPlain();
                    var inner = new List<Inline>();
                    ParseInlineCore(input, i + 2, close, inner, depth + 1);
                    output.Add(new StrikeInline(inner));
                    i = close + 2;
                    continue;
                }
            }

            // 10. Highlight `==...==`
            if (ch == '=' && i + 1 < end && input[i + 1] == '=')
            {
                int close = FindClosingDelimiter(input, i + 2, end, "==", requireWordBoundary: false);
                if (close > i + 2)
                {
                    FlushPlain();
                    var inner = new List<Inline>();
                    ParseInlineCore(input, i + 2, close, inner, depth + 1);
                    output.Add(new HighlightInline(inner));
                    i = close + 2;
                    continue;
                }
            }

            // 11. Italic `*...*` or `_..._`
            if ((ch == '*' || ch == '_') && (i + 1 >= end || input[i + 1] != ch))
            {
                bool blockedUnderscore = ch == '_' && i > start && char.IsAsciiLetterOrDigit(input[i - 1]);
                if (!blockedUnderscore && i + 1 < end && !char.IsWhiteSpace(input[i + 1]))
                {
                    int close = FindSingleClosingChar(input, i + 1, end, ch, requireWordBoundary: ch == '_');
                    if (close > i + 1)
                    {
                        FlushPlain();
                        var inner = new List<Inline>();
                        ParseInlineCore(input, i + 1, close, inner, depth + 1);
                        output.Add(new EmphasisInline(inner));
                        i = close + 1;
                        continue;
                    }
                }
            }

            plain.Append(ch);
            i++;
        }

        FlushPlain();
    }

    private static bool IsEscapable(char c) =>
        c is '\\' or '`' or '*' or '_' or '{' or '}' or '[' or ']' or '(' or ')' or '#' or '+' or '-' or '.' or '!' or '~' or '=' or '>' or '|' or '<';

    private static int FindMatchingBackticks(string input, int from, int end, int count)
    {
        int i = from;
        while (i < end)
        {
            if (input[i] == '`')
            {
                int run = 0;
                while (i + run < end && input[i + run] == '`') run++;
                if (run == count) return i;
                i += run;
                continue;
            }
            i++;
        }
        return -1;
    }

    private static int FindClosingDelimiter(string input, int from, int end, string delim, bool requireWordBoundary)
    {
        if (from >= end || char.IsWhiteSpace(input[from])) return -1;
        int i = from;
        int dLen = delim.Length;
        while (i <= end - dLen)
        {
            if (input[i] == '\\' && i + 1 < end)
            {
                i += 2;
                continue;
            }
            if (input[i] == '`')
            {
                int tickCount = 0;
                while (i + tickCount < end && input[i + tickCount] == '`') tickCount++;
                int closeTick = FindMatchingBackticks(input, i + tickCount, end, tickCount);
                i = closeTick >= 0 ? closeTick + tickCount : i + tickCount;
                continue;
            }
            if (string.CompareOrdinal(input, i, delim, 0, dLen) == 0)
            {
                if (i > from && !char.IsWhiteSpace(input[i - 1]))
                {
                    int after = i + dLen;
                    bool okBoundary = !requireWordBoundary || after >= end || !char.IsAsciiLetterOrDigit(input[after]);
                    if (okBoundary) return i;
                }
            }
            i++;
        }
        return -1;
    }

    private static int FindSingleClosingChar(string input, int from, int end, char marker, bool requireWordBoundary)
    {
        int i = from;
        while (i < end)
        {
            if (input[i] == '\\' && i + 1 < end)
            {
                i += 2;
                continue;
            }
            if (input[i] == '`')
            {
                int tickCount = 0;
                while (i + tickCount < end && input[i + tickCount] == '`') tickCount++;
                int closeTick = FindMatchingBackticks(input, i + tickCount, end, tickCount);
                i = closeTick >= 0 ? closeTick + tickCount : i + tickCount;
                continue;
            }
            if (input[i] == marker)
            {
                // Skip `**` or `__` runs inside `*...*` so `**bold**` inside `*italic **bold***` still works
                if (i + 1 < end && input[i + 1] == marker)
                {
                    if (i + 2 < end && input[i + 2] == marker)
                    {
                        // Triple marker at end of `*a **b***`: first two close bold, third closes italic.
                        i += 2;
                        continue;
                    }
                    i += 2;
                    continue;
                }
                if (i > from && !char.IsWhiteSpace(input[i - 1]))
                {
                    int after = i + 1;
                    bool okBoundary = !requireWordBoundary || after >= end || !char.IsAsciiLetterOrDigit(input[after]);
                    if (okBoundary) return i;
                }
            }
            i++;
        }
        return -1;
    }

    private static bool TryParseLinkOrImage(
        string input, int openBracket, int end,
        out int labelStart, out int labelEnd, out string url, out int after)
    {
        labelStart = openBracket + 1;
        labelEnd = -1;
        url = "";
        after = openBracket;

        int depth = 0;
        int i = openBracket + 1;
        while (i < end)
        {
            if (input[i] == '\\' && i + 1 < end) { i += 2; continue; }
            if (input[i] == '[') depth++;
            else if (input[i] == ']')
            {
                if (depth == 0) { labelEnd = i; break; }
                depth--;
            }
            i++;
        }
        if (labelEnd < 0 || labelEnd + 1 >= end || input[labelEnd + 1] != '(') return false;

        int parenDepth = 0;
        int uStart = labelEnd + 2;
        int uEnd = -1;
        for (int j = uStart; j < end; j++)
        {
            if (input[j] == '\\' && j + 1 < end) { j++; continue; }
            if (input[j] == '(') parenDepth++;
            else if (input[j] == ')')
            {
                if (parenDepth == 0) { uEnd = j; break; }
                parenDepth--;
            }
        }
        if (uEnd < uStart) return false;

        string rawDest = input[uStart..uEnd].Trim();
        // Strip optional title: `https://example.com "Title"` or `<https://example.com>`
        if (rawDest.StartsWith('<'))
        {
            int gt = rawDest.IndexOf('>');
            if (gt > 1) rawDest = rawDest[1..gt];
        }
        else
        {
            int sp = rawDest.IndexOfAny([' ', '\t']);
            if (sp > 0) rawDest = rawDest[..sp];
        }
        if (string.IsNullOrEmpty(rawDest)) return false;

        url = rawDest;
        after = uEnd + 1;
        return true;
    }

    // ---------- Smart Markdown Editor Helpers (Enter list continuation & Tab indentation) ----------

    /// <summary>
    /// Handles Enter inside a Markdown thought editor: continues unordered lists, ordered lists (auto-incrementing
    /// the index), task lists, and blockquotes; pressing Enter on an empty list/quote item clears the marker.
    /// Works identically with WinUI 3's internal bare <c>\r</c> and canonical <c>\n</c>.
    /// </summary>
    public static EditResult? TryHandleEditorEnter(string text, int selectionStart, int selectionLength, string newline = "\r")
    {
        if (selectionLength != 0) return null;
        if (selectionStart < 0 || selectionStart > text.Length) return null;

        int lineStart = FindLineStart(text, selectionStart);
        int lineEnd = FindLineEnd(text, selectionStart);
        string line = text[lineStart..lineEnd];
        string beforeCaret = text[lineStart..selectionStart];

        // Only auto-continue when the caret is at or past the marker prefix
        if (TryMatchEditorContinuation(line, beforeCaret, out string? nextPrefix, out int prefixEndOffset))
        {
            // Empty list/quote item (only marker + optional whitespace) -> clear marker to exit list
            if (string.IsNullOrWhiteSpace(line[prefixEndOffset..]) && selectionStart >= lineStart + prefixEndOffset)
            {
                string cleared = text[..lineStart] + text[lineEnd..];
                return new EditResult(cleared, lineStart, 0);
            }
            if (nextPrefix is not null)
            {
                string insert = newline + nextPrefix;
                string updated = text[..selectionStart] + insert + text[selectionStart..];
                return new EditResult(updated, selectionStart + insert.Length, 0);
            }
        }
        return null;
    }

    /// <summary>
    /// Handles Tab / Shift+Tab on Markdown list lines (or multi-line selections) to indent/outdent by 2 spaces.
    /// Returns <c>null</c> on non-list single lines so normal dialog focus navigation stays untouched.
    /// </summary>
    public static EditResult? TryHandleEditorTab(string text, int selectionStart, int selectionLength, bool shift)
    {
        if (selectionStart < 0 || selectionStart > text.Length) return null;
        int selEnd = Math.Clamp(selectionStart + Math.Max(0, selectionLength), 0, text.Length);

        int firstLineStart = FindLineStart(text, selectionStart);
        int lastLineEnd = FindLineEnd(text, selEnd);
        string span = text[firstLineStart..lastLineEnd];

        bool multiLine = span.IndexOfAny(['\r', '\n']) >= 0;
        if (!multiLine && !AnyListLineRx.IsMatch(span))
            return null;

        var sb = new StringBuilder(span.Length + 8);
        int firstLineDelta = 0;
        int totalDelta = 0;
        int pos = 0;
        bool isFirstLine = true;

        while (pos <= span.Length)
        {
            int nextNl = span.IndexOfAny(['\r', '\n'], pos);
            int lineEndLocal = nextNl >= 0 ? nextNl : span.Length;
            string line = span[pos..lineEndLocal];
            int delta = 0;

            if (!shift)
            {
                sb.Append("  ").Append(line);
                delta = 2;
            }
            else if (line.StartsWith("  ", StringComparison.Ordinal))
            {
                sb.Append(line, 2, line.Length - 2);
                delta = -2;
            }
            else if (line.StartsWith(' ') || line.StartsWith('\t'))
            {
                sb.Append(line, 1, line.Length - 1);
                delta = -1;
            }
            else
            {
                sb.Append(line);
            }

            if (isFirstLine)
            {
                firstLineDelta = delta;
                isFirstLine = false;
            }
            totalDelta += delta;

            if (nextNl < 0) break;
            if (span[nextNl] == '\r' && nextNl + 1 < span.Length && span[nextNl + 1] == '\n')
            {
                sb.Append("\r\n");
                pos = nextNl + 2;
            }
            else
            {
                sb.Append(span[nextNl]);
                pos = nextNl + 1;
            }
        }

        if (totalDelta == 0) return new EditResult(text, selectionStart, selectionLength);

        string updated = text[..firstLineStart] + sb + text[lastLineEnd..];
        int newSelStart = Math.Max(firstLineStart, selectionStart + firstLineDelta);
        int newSelLen = selectionLength == 0 ? 0 : Math.Max(0, selectionLength + (totalDelta - firstLineDelta));
        return new EditResult(updated, newSelStart, newSelLen);
    }

    private static bool TryMatchEditorContinuation(string line, string beforeCaret, out string? nextPrefix, out int prefixEndOffset)
    {
        nextPrefix = null;
        prefixEndOffset = 0;

        var tm = EditorTaskRx.Match(line);
        if (tm.Success)
        {
            prefixEndOffset = tm.Groups[5].Index;
            if (beforeCaret.Length < prefixEndOffset) return false;
            nextPrefix = $"{tm.Groups[1].Value}{tm.Groups[2].Value} [ ] ";
            return true;
        }

        var um = EditorBulletRx.Match(line);
        if (um.Success)
        {
            prefixEndOffset = um.Groups[4].Index;
            if (beforeCaret.Length < prefixEndOffset) return false;
            nextPrefix = $"{um.Groups[1].Value}{um.Groups[2].Value}{um.Groups[3].Value}";
            return true;
        }

        var om = EditorOrderedRx.Match(line);
        if (om.Success && int.TryParse(om.Groups[2].Value, out int n))
        {
            prefixEndOffset = om.Groups[5].Index;
            if (beforeCaret.Length < prefixEndOffset) return false;
            nextPrefix = $"{om.Groups[1].Value}{n + 1}{om.Groups[3].Value}{om.Groups[4].Value}";
            return true;
        }

        var com = EditorCjkOrderedRx.Match(line);
        if (com.Success && int.TryParse(com.Groups[2].Value, out int cn))
        {
            prefixEndOffset = com.Groups[5].Index;
            if (beforeCaret.Length < prefixEndOffset) return false;
            nextPrefix = $"{com.Groups[1].Value}{cn + 1}{com.Groups[3].Value}{com.Groups[4].Value}";
            return true;
        }

        var qm = EditorQuoteRx.Match(line);
        if (qm.Success)
        {
            prefixEndOffset = qm.Groups[3].Index;
            if (beforeCaret.Length < prefixEndOffset) return false;
            nextPrefix = $"{qm.Groups[1].Value}{qm.Groups[2].Value}";
            return true;
        }

        return false;
    }

    private static int FindLineStart(string text, int index)
    {
        int i = Math.Min(index, text.Length) - 1;
        while (i >= 0 && text[i] != '\n' && text[i] != '\r') i--;
        return i + 1;
    }

    private static int FindLineEnd(string text, int index)
    {
        int i = Math.Min(index, text.Length);
        while (i < text.Length && text[i] != '\n' && text[i] != '\r') i++;
        return i;
    }
}
