/// 新按键区的符号表。每一组都按中文 / 英文文本里的使用频率从高到低排列。
///
/// 主页面只直接放「，」「。」两个键；其余常用标点挂在它们的长按条上，
/// 再往下的进数字页（第 2、3 行）和符号页。全部是纯数据，不依赖 UIKit。
enum Symbols {
    // MARK: 主页面长按条

    /// 中文「，」键：句中停顿与引号
    static let zhComma = ["、", "：", "“", "”", "；"]
    /// 中文「。」键：句末标点与成对的括号
    static let zhPeriod = ["？", "！", "…", "（", "）", "《", "》", "—"]

    /// 英文 `,` 键
    static let enComma = ["'", "\"", "“", "”", "‘", "’"]
    /// 英文 `.` 键
    static let enPeriod = ["?", "!", "…", "-", ":", ";", "(", ")"]

    /// 首行字母键长按得到的数字（q–p 对应 1–0，同系统键盘）
    static let topRowDigits = Array(zip("qwertyuiop", "1234567890")).map { (String($0.0), String($0.1)) }

    // MARK: 数字页（123）

    /// 第 2 行：中文文本里常用的半角符号
    static let zhNumberRow = ["-", "/", "@", "#", "%", "&", "*", "+", "=", "￥"]
    /// 第 3 行：中文标点，顺序同主页面长按条的频率
    static let zhNumberPunct = ["，", "。", "？", "！", "、", "：", "…"]

    /// 英文数字页第 2、3 行，同系统英文键盘
    static let enNumberRow = ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""]
    static let enNumberPunct = [".", ",", "?", "!", "'"]

    // MARK: 符号页（#+=）

    /// 中文符号页第 1 行：长按条里没有的成对标点
    static let zhSymbolRow1 = ["【", "】", "〈", "〉", "「", "」", "『", "』", "·", "～"]
    /// 中文符号页第 2 行：半角技术符号
    static let zhSymbolRow2 = ["[", "]", "{", "}", "<", ">", "\\", "|", "^", "`"]
    /// 中文符号页第 3 行：半角标点（中文状态下输英文、网址时用）
    static let zhSymbolPunct = [".", ",", "?", "!", "'", "\""]

    /// 英文符号页，同系统英文键盘
    static let enSymbolRow1 = ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
    static let enSymbolRow2 = ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"]
    static let enSymbolPunct = [".", ",", "?", "!", "'"]

    // MARK: 九宫格数字页（5 列等宽）

    /// 左列第 1 行的键是「-」，长按出算术符号
    static let zhGridMinusStrip = ["+", "=", "_", "%", "￥"]
    static let enGridMinusStrip = ["+", "=", "_", "%", "$"]
    /// 左列第 2 行的键是「/」，长按出网址、技术符号
    static let zhGridSlashStrip = ["\\", "|", "@", "#", "&", "*"]
    static let enGridSlashStrip = ["\\", "|", "@", "#", "&", "*"]

    /// 九宫格数字页两侧的符号：左列前两行（键 + 长按条），右列第 2、3 行（同主页面，长按条也相同）
    static func gridPage(zh: Bool) -> (minus: String, minusStrip: [String], slash: String, slashStrip: [String], period: String, comma: String) {
        zh ? ("-", zhGridMinusStrip, "/", zhGridSlashStrip, "。", "，")
           : ("-", enGridMinusStrip, "/", enGridSlashStrip, ".", ",")
    }

    // MARK: 汇总

    /// 数字页（10 键数字行）每一行的符号（键数：10 / 10 / 7，中文）
    static func numberPage(zh: Bool) -> (row: [String], punct: [String]) {
        zh ? (zhNumberRow, zhNumberPunct) : (enNumberRow, enNumberPunct)
    }

    static func symbolPage(zh: Bool) -> (row1: [String], row2: [String], punct: [String]) {
        zh ? (zhSymbolRow1, zhSymbolRow2, zhSymbolPunct) : (enSymbolRow1, enSymbolRow2, enSymbolPunct)
    }

    static func commaStrip(zh: Bool) -> [String] { zh ? zhComma : enComma }
    static func periodStrip(zh: Bool) -> [String] { zh ? zhPeriod : enPeriod }
}

