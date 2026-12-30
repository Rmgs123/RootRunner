//! Строки терминала в виде готовых к рисованию кусков одного стиля.

use rootrunner_core::agent;
use rootrunner_terminal::{Cell, CellStyle, Color, Row};

pub const INK: u32 = 0xd1dee8ff;
pub const BOLD: i64 = 1;
pub const ITALIC: i64 = 2;
pub const UNDERLINE: i64 = 4;
/// Цвет по умолчанию под инверсией: фон экрана клиента.
const BACK: u32 = 0x0a0f14ff;

/// Первые шестнадцать цветов подобраны под тёмный экран: синий и серый читаются.
const BASE: [u32; 16] = [
    0x2b3540ff, 0xf0616dff, 0x5fd68cff, 0xe5b454ff, 0x5aa2f5ff, 0xc586e0ff, 0x4fc8d8ff, 0xc9d3ddff,
    0x6b7a89ff, 0xff8a93ff, 0x86f0adff, 0xffd37aff, 0x8cc0ffff, 0xdda8f2ff, 0x82e6f2ff, 0xf4f8fcff,
];

#[derive(Debug, PartialEq, Eq)]
pub struct Run {
    pub column: i64,
    pub width: i64,
    pub text: String,
    pub ink: u32,
    /// 0 — фона нет.
    pub back: u32,
    pub marks: i64,
}

fn palette(index: u8) -> u32 {
    let rgb = |r: u32, g: u32, b: u32| (r << 24) | (g << 16) | (b << 8) | 0xff;
    match index {
        0..=15 => BASE[usize::from(index)],
        16..=231 => {
            let k = u32::from(index) - 16;
            let level = |v: u32| if v == 0 { 0 } else { 55 + v * 40 };
            rgb(level(k / 36), level(k / 6 % 6), level(k % 6))
        }
        _ => {
            let v = 8 + (u32::from(index) - 232) * 10;
            rgb(v, v, v)
        }
    }
}

fn paint(color: Color, bold: bool) -> Option<u32> {
    match color {
        Color::Default => None,
        // Жирный обычный цвет терминалы показывают ярким.
        Color::Indexed(k @ 0..=7) if bold => Some(palette(k + 8)),
        Color::Indexed(k) => Some(palette(k)),
        Color::Rgb { r, g, b } => Some(u32::from_be_bytes([r, g, b, 0xff])),
    }
}

fn colours(style: &CellStyle) -> (u32, u32) {
    let mut ink = paint(style.fg, style.bold).unwrap_or(INK);
    let mut back = paint(style.bg, false).unwrap_or(0);
    if style.inverse {
        (ink, back) = (if back == 0 { BACK } else { back }, ink);
    }
    if style.dim {
        ink = (ink & 0xffff_ff00) | 0x99;
    }
    (ink, back)
}

/// Буквы, у которых в моноширинном шрифте точно ширина ячейки. Остальные знаки рисуются по одному,
/// иначе запасной шрифт сдвинул бы всю строку.
fn plain(text: &str) -> bool {
    let mut chars = text.chars();
    matches!(
        (chars.next(), chars.next()),
        (Some(' '..='~' | 'А'..='я' | 'Ё' | 'ё'), None)
    )
}

pub fn runs(row: &Row) -> Vec<Run> {
    let mut out: Vec<Run> = Vec::new();
    let mut joinable = false;
    for (column, cell) in row.cells.iter().enumerate() {
        if cell.width == 0 {
            continue;
        }
        let Cell { text, width, style } = cell;
        let (ink, back) = colours(style);
        let marks = i64::from(style.bold) * BOLD
            + i64::from(style.italic) * ITALIC
            + i64::from(style.underline) * UNDERLINE;
        let blank = text.is_empty() || text == " ";
        if blank && back == 0 && !style.underline {
            // Пробелы дописывает следующее слово того же стиля. В конце строки они ничего не стоят.
            continue;
        }
        let text = if text.is_empty() { " " } else { text.as_str() };
        let simple = *width == 1 && plain(text);
        let column = column as i64;
        match out.last_mut() {
            Some(run)
                if joinable
                    && simple
                    && (run.ink, run.back, run.marks) == (ink, back, marks)
                    && (run.column + run.width == column || (back == 0 && !style.underline)) =>
            {
                let gap = column - run.column - run.width;
                run.text.extend(std::iter::repeat_n(' ', gap as usize));
                run.text.push_str(text);
                run.width += gap + 1;
            }
            _ => out.push(Run {
                column,
                width: i64::from(*width),
                text: text.into(),
                ink,
                back,
                marks,
            }),
        }
        joinable = simple;
    }
    out
}

/// Больше кусков в строке бывает только у радужного вывода. Другим она уходит одним цветом.
const PATCHWORK: usize = 160;

/// Строка для показа другим участникам.
pub fn shown(row: &Row) -> Vec<agent::Run> {
    let mut parts = runs(row);
    if parts.len() > PATCHWORK {
        let mut plain = row.clone();
        for cell in &mut plain.cells {
            cell.style = CellStyle::default();
        }
        parts = runs(&plain);
    }
    let part = |run: Run| {
        let marks = run.marks as u8;
        agent::Run(
            run.column as u16,
            run.width as u16,
            run.text,
            run.ink,
            run.back,
            marks,
        )
    };
    parts.into_iter().map(part).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use rootrunner_terminal::{Limits, Size, Terminal};

    fn line(bytes: &str) -> Vec<Run> {
        let mut term = Terminal::new(Size::new(30, 3), Limits::default()).unwrap();
        term.feed(bytes.as_bytes());
        runs(&term.snapshot().rows[0])
    }

    #[test]
    fn neighbours_of_one_style_make_one_run_and_blanks_cost_nothing() {
        let out = line("ab  \x1b[31mкрасный\x1b[0m");
        assert_eq!(out.len(), 2);
        assert_eq!(
            (out[0].column, out[0].text.as_str(), out[0].back),
            (0, "ab", 0)
        );
        assert_eq!((out[1].column, out[1].width, out[1].ink), (4, 7, BASE[1]));
        assert!(line("").is_empty());
        let words = line("ls  -la\x1b[4m a\x1b[0m b");
        assert_eq!((words[0].text.as_str(), words[0].width), ("ls  -la", 7));
        assert_eq!(
            (words[1].text.as_str(), words[1].marks, words[2].column),
            (" a", UNDERLINE, 10)
        );
    }

    #[test]
    fn unusual_and_wide_signs_keep_their_own_columns() {
        let out = line("a│b漢c");
        let at: Vec<_> = out
            .iter()
            .map(|r| (r.column, r.width, r.text.as_str()))
            .collect();
        assert_eq!(
            at,
            [
                (0, 1, "a"),
                (1, 1, "│"),
                (2, 1, "b"),
                (3, 2, "漢"),
                (5, 1, "c")
            ]
        );
    }

    #[test]
    fn a_rainbow_is_shown_in_one_colour() {
        let mut term = Terminal::new(Size::new(200, 2), Limits::default()).unwrap();
        for k in 0..200 {
            term.feed(format!("\x1b[38;5;{}mx", 16 + k).as_bytes());
        }
        let row = &term.snapshot().rows[0];
        assert_eq!(runs(row).len(), 200);
        let seen = shown(row);
        assert_eq!((seen.len(), seen[0].1, seen[0].3), (1, 200, INK));
        term.feed(b"\r\n\x1b[31mab\x1b[0m c");
        let seen = shown(&term.snapshot().rows[1]);
        assert_eq!(seen[0], agent::Run(0, 2, "ab".into(), BASE[1], 0, 0));
    }

    #[test]
    fn inverse_bold_and_background_are_ready_colours() {
        let out = line("\x1b[7m x \x1b[0m\x1b[1;34mb\x1b[0m\x1b[48;5;196m \x1b[0m");
        assert_eq!(
            (out[0].text.as_str(), out[0].ink, out[0].back),
            (" x ", BACK, INK)
        );
        assert_eq!((out[1].ink, out[1].marks), (BASE[12], BOLD));
        assert_eq!((out[2].text.as_str(), out[2].back), (" ", 0xff0000ff));
        assert_eq!(palette(255), 0xeeeeeeff);
    }
}
