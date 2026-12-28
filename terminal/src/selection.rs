//! Извлечение текста выделения с видимого экрана с учётом переносов (`wrapped`)
//! и широких ячеек (TERM-08).

use crate::types::{CellPos, Row};

/// Извлекает текст выделения `[start..=end]` (включительно по обоим концам, порядок может быть любым)
/// из видимых строк экрана.
///
/// - Автоматически нормализует порядок `start`/`end` и обрезает координаты к границам сетки.
/// - Корректно включает широкий символ, даже если конец или начало выделения попали на его вторую половину.
/// - Перенесённые по правому краю строки (`row.wrapped == true`) склеиваются без вставки `\n`.
/// - Обычные строки разделяются `\n`, хвостовые неинициализированные пустые ячейки отбрасываются.
pub(crate) fn extract_selection(rows: &[Row], start: CellPos, end: CellPos) -> String {
    if rows.is_empty() {
        return String::new();
    }
    let max_row = rows.len() - 1;
    let cols = rows[0].cells.len();
    if cols == 0 {
        return String::new();
    }
    let max_col = cols - 1;

    let mut a = (
        usize::from(start.row).min(max_row),
        usize::from(start.column).min(max_col),
    );
    let mut b = (
        usize::from(end.row).min(max_row),
        usize::from(end.column).min(max_col),
    );
    if a > b {
        std::mem::swap(&mut a, &mut b);
    }

    let (start_row, start_col) = a;
    let (end_row, end_col) = b;

    let mut out = String::new();
    for (r_idx, row) in rows.iter().enumerate().take(end_row + 1).skip(start_row) {
        let mut c_start = if r_idx == start_row { start_col } else { 0 };
        let mut c_end = if r_idx == end_row { end_col } else { max_col };

        // Если начало попало на вторую половинку широкого символа — захватываем первую.
        if c_start > 0 && row.cells[c_start].width == 0 {
            c_start -= 1;
        }
        // Если конец попал на первую половинку широкого символа — захватываем его целиком.
        if c_end + 1 < cols && row.cells[c_end].width == 2 {
            c_end += 1;
        }

        let mut line = String::new();
        let mut last_present = 0usize;
        for cell in &row.cells[c_start..=c_end] {
            if cell.width == 0 {
                continue;
            }
            if cell.text.is_empty() {
                line.push(' ');
            } else {
                line.push_str(&cell.text);
                last_present = line.len();
            }
        }

        let is_last_selected_row = r_idx == end_row;
        let full_to_right_edge = c_end == max_col;

        if row.wrapped && full_to_right_edge && !is_last_selected_row {
            // Перенесённая строка продолжается на следующей без искусственного '\n'.
            line.truncate(last_present);
            out.push_str(&line);
        } else {
            line.truncate(last_present);
            out.push_str(&line);
            if !is_last_selected_row {
                out.push('\n');
            }
        }
    }

    out
}
