using System.Text.RegularExpressions;

namespace PSAITerminal;

/// <summary>
/// 在 ConvertFrom-Json 将重复字段合并、将单元素数组展开之前检查流事件和工具参数。
/// 两个宿主的 JSON 转换器对注释、尾逗号和非标准字符串的容忍度不同。
/// </summary>
public static class StreamJson
{
    private static readonly Regex Token = new(
        """\G[ \t\r\n]*(?:"(?>[^"\\\x00-\x1f]+|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|true|false|null|[{}\[\],:])""",
        RegexOptions.CultureInvariant, TimeSpan.FromSeconds(1));

    public static void ValidateObject(string json)
    {
        int offset = 0;
        string Next()
        {
            var match = Token.Match(json, offset);
            if (!match.Success) throw new FormatException("JSON 数据残缺或格式错误。");
            offset += match.Length;
            return match.Value.TrimStart();
        }

        void ReadContainer(bool isObject, int depth)
        {
            if (depth > 64) throw new FormatException("JSON 嵌套过深。");
            var keys = isObject ? new HashSet<string>(StringComparer.OrdinalIgnoreCase) : null;
            var end = isObject ? "}" : "]";
            string token = Next();
            if (token == end) return;
            while (true)
            {
                if (keys != null)
                {
                    if (token[0] != '"' || Next() != ":") throw new FormatException("JSON 字段无效。");
                    if (!keys.Add(Regex.Unescape(token))) throw new FormatException("JSON 字段重复。");
                    token = Next();
                }
                if (token == "{" || token == "[") ReadContainer(token == "{", depth + 1);
                else if (token is "," or ":" or "}" or "]") throw new FormatException("JSON 值无效。");
                token = Next();
                if (token == end) return;
                if (token != ",") throw new FormatException("JSON 分隔符无效。");
                token = Next();
            }
        }

        if (Next() != "{") throw new FormatException("JSON 必须是对象。");
        ReadContainer(true, 1);
        if (json.Substring(offset).Trim(' ', '\t', '\r', '\n').Length != 0)
            throw new FormatException("JSON 对象后存在多余内容。");
    }
}
