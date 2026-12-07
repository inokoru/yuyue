//! Stable whole-book page estimation for reflowable books (EPUB, TXT, MOBI, Markdown).
//!
//! Naive `current_section.units / current_section.page_count` estimates swing wildly whenever the
//! reader lands on a cover, epigraph, illustration break, or short chapter. This module combines
//! typography/viewport geometry with outlier-resistant calibration from observed section layouts
//! so all four platforms (macOS, iOS, Android, Windows) report identical, rock-steady book totals.

/// Observed layout sample of one section under the active typography and viewport.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SectionPageSample {
    /// Text units (`SectionInfo.units`) of the laid-out section.
    pub units: u32,
    /// Number of laid-out pages (`layout.pageCount`) for that section.
    pub page_count: u32,
}

/// Stable whole-book page estimate for a reflowable book under current typography.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct BookPageEstimate {
    /// Estimated current page in the whole book (1-based, clamped to `1..=total_pages`).
    pub current_page: u32,
    /// Estimated total pages in the whole book (at least 1).
    pub total_pages: u32,
    /// Calibrated stable text units per page used for this estimate.
    pub units_per_page: f64,
    /// Estimated minutes remaining in the whole book (0 when finished, otherwise at least 1).
    pub remaining_minutes: u32,
}

/// Default units per page when neither viewport dimensions nor layout samples are available.
pub const FALLBACK_UNITS_PER_PAGE: f64 = 450.0;
const DEFAULT_FONT_SIZE: f64 = 18.0;
const DEFAULT_LINE_HEIGHT: f64 = 1.9;
const DEFAULT_VERTICAL_CHROME: f64 = 144.0;
const FILL_FACTOR: f64 = 0.78;
const MIN_UNITS_PER_PAGE: f64 = 80.0;
const MAX_UNITS_PER_PAGE: f64 = 4000.0;

/// Estimates a stable whole-book page count, current page, and remaining reading minutes.
///
/// - Uses typography/viewport geometry as a deterministic baseline (so covers, epigraphs, and
///   scrolled mode never explode).
/// - Calibrates smoothly against observed section layouts using tail-page adjustment and a
///   weighted median, ignoring under-filled single-page sections and clamping outlier densities.
#[uniffi::export]
pub fn book_page_estimate(
    total_units: u64,
    book_fraction: f64,
    total_read_minutes: u32,
    font_size: f64,
    line_height: f64,
    viewport_width: f64,
    viewport_height: f64,
    side_margin: f64,
    columns: u32,
    samples: Vec<SectionPageSample>,
) -> BookPageEstimate {
    let frac = if book_fraction.is_finite() { book_fraction.clamp(0.0, 1.0) } else { 0.0 };
    let geom = geometry_units_per_page(font_size, line_height, viewport_width, viewport_height, side_margin, columns);
    let units_per_page = calibrate_units_per_page(geom, &samples);

    let total_pages = if total_units == 0 {
        1
    } else {
        ((total_units as f64) / units_per_page).ceil().max(1.0).min(u32::MAX as f64) as u32
    };

    let current_page = page_at_fraction(frac, total_pages);

    let remaining_minutes = if total_units == 0 || frac >= 0.999 {
        0
    } else {
        let base_total_min = if total_read_minutes > 0 {
            total_read_minutes as f64
        } else {
            (total_units as f64) / 300.0
        };
        ((base_total_min * (1.0 - frac)).round() as u32).max(1)
    };

    BookPageEstimate {
        current_page,
        total_pages,
        units_per_page,
        remaining_minutes,
    }
}

/// Maps a 0–1 whole-book fraction to a 1-based page number within `1..=total_pages`.
fn page_at_fraction(fraction: f64, total_pages: u32) -> u32 {
    let max_p = total_pages.max(1);
    if max_p <= 1 {
        return 1;
    }
    let f = if fraction.is_finite() { fraction.clamp(0.0, 1.0) } else { 0.0 };
    let idx = (f * ((max_p - 1) as f64)).round() as u32;
    (idx + 1).clamp(1, max_p)
}

/// Deterministic baseline text units per page from active typography and viewport geometry.
fn geometry_units_per_page(
    font_size: f64,
    line_height: f64,
    viewport_width: f64,
    viewport_height: f64,
    side_margin: f64,
    columns: u32,
) -> f64 {
    let fs = if font_size.is_finite() && font_size > 0.0 {
        font_size.clamp(10.0, 48.0)
    } else {
        DEFAULT_FONT_SIZE
    };
    let lh = if line_height.is_finite() && line_height > 0.0 {
        line_height.clamp(1.1, 3.0)
    } else {
        DEFAULT_LINE_HEIGHT
    };
    let cols = columns.clamp(1, 2) as f64;

    if viewport_width.is_finite()
        && viewport_height.is_finite()
        && viewport_width > 0.0
        && viewport_height > 0.0
    {
        let usable_w = if side_margin.is_finite() && side_margin > 0.0 {
            (viewport_width - 2.0 * cols * side_margin).max(160.0 * cols).min(viewport_width)
        } else {
            let default_w = (viewport_width - 48.0 * cols).max(160.0 * cols);
            default_w.min(680.0 * cols)
        };
        let usable_h = (viewport_height - DEFAULT_VERTICAL_CHROME)
            .max(viewport_height * 0.70)
            .max(180.0);
        let chars_per_line = usable_w / fs;
        let lines_per_page = usable_h / (fs * lh);
        return (chars_per_line * lines_per_page * FILL_FACTOR)
            .clamp(MIN_UNITS_PER_PAGE, MAX_UNITS_PER_PAGE);
    }

    let font_scale = (DEFAULT_FONT_SIZE / fs).powi(2);
    let lh_scale = DEFAULT_LINE_HEIGHT / lh;
    (FALLBACK_UNITS_PER_PAGE * cols * font_scale * lh_scale)
        .clamp(MIN_UNITS_PER_PAGE, MAX_UNITS_PER_PAGE)
}

/// Blends the geometry baseline with a weighted median of valid section layout samples.
fn calibrate_units_per_page(geom: f64, samples: &[SectionPageSample]) -> f64 {
    let min_single_page_units = geom * 0.65;
    let lo_clamp = (geom * 0.40).max(MIN_UNITS_PER_PAGE);
    let hi_clamp = (geom * 2.50).min(MAX_UNITS_PER_PAGE);

    let mut weighted: Vec<(f64, f64)> = Vec::new();
    let mut observed_pages = 0.0;

    for s in samples {
        if s.units == 0 || s.page_count == 0 {
            continue;
        }
        let units = s.units as f64;
        // Skip under-filled single-page sections (covers, epigraphs, short notes, divider pages).
        if s.page_count == 1 && units < min_single_page_units {
            continue;
        }
        // Account for average half-page trailing whitespace on the last page of a chapter.
        let eff_pages = if s.page_count == 1 { 1.0 } else { (s.page_count as f64) - 0.5 };
        let density = (units / eff_pages).clamp(lo_clamp, hi_clamp);
        weighted.push((density, eff_pages));
        observed_pages += eff_pages;
    }

    if weighted.is_empty() || observed_pages <= 0.0 {
        return geom;
    }

    weighted.sort_by(|a, b| a.0.total_cmp(&b.0));

    let half = observed_pages * 0.5;
    let mut acc = 0.0;
    let mut median = weighted[weighted.len() - 1].0;
    for (density, weight) in &weighted {
        acc += *weight;
        if acc >= half {
            median = *density;
            break;
        }
    }

    // Converge smoothly toward observed layout density as more real pages are seen.
    let blend = (observed_pages / (observed_pages + 3.0)).clamp(0.0, 0.92);
    (geom * (1.0 - blend) + median * blend).clamp(MIN_UNITS_PER_PAGE, MAX_UNITS_PER_PAGE)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ignores_covers_epigraphs_and_short_chapters() {
        // 150k-unit book on an iPhone viewport: landing on a 95-unit epigraph or 0-unit cover
        // must NOT explode total_pages.
        let on_cover = book_page_estimate(
            150_000,
            0.0,
            500,
            18.0,
            1.95,
            390.0,
            844.0,
            24.0,
            1,
            vec![SectionPageSample { units: 0, page_count: 1 }],
        );
        let on_epigraph = book_page_estimate(
            150_000,
            0.001,
            500,
            18.0,
            1.95,
            390.0,
            844.0,
            24.0,
            1,
            vec![SectionPageSample { units: 95, page_count: 1 }],
        );
        assert_eq!(on_cover.total_pages, on_epigraph.total_pages);
        assert!(
            (350..=650).contains(&on_epigraph.total_pages),
            "expected reasonable phone total, got {}",
            on_epigraph.total_pages
        );
        assert_eq!(on_cover.current_page, 1);
    }

    #[test]
    fn calibrates_smoothly_and_stays_stable_when_visiting_short_chapters() {
        let normal_samples = vec![
            SectionPageSample { units: 6_300, page_count: 15 },
            SectionPageSample { units: 8_400, page_count: 20 },
        ];
        let after_long = book_page_estimate(
            146_000, 0.35, 480, 18.0, 1.9, 390.0, 844.0, 24.0, 1, normal_samples.clone(),
        );

        // Now user flips into a 120-unit divider chapter and a 1-page illustration break.
        let mut with_short = normal_samples;
        with_short.push(SectionPageSample { units: 120, page_count: 1 });
        with_short.push(SectionPageSample { units: 40, page_count: 1 });
        let on_short = book_page_estimate(
            146_000, 0.36, 480, 18.0, 1.9, 390.0, 844.0, 24.0, 1, with_short,
        );

        assert_eq!(after_long.total_pages, on_short.total_pages);
        assert!(on_short.current_page >= after_long.current_page);
    }

    #[test]
    fn larger_font_increases_total_pages_and_two_columns_reduces_spreads() {
        let small = book_page_estimate(100_000, 0.5, 330, 15.0, 1.8, 390.0, 844.0, 24.0, 1, vec![]);
        let large = book_page_estimate(100_000, 0.5, 330, 24.0, 1.8, 390.0, 844.0, 24.0, 1, vec![]);
        assert!(large.total_pages > small.total_pages);

        let one_col = book_page_estimate(100_000, 0.5, 330, 18.0, 1.9, 1280.0, 800.0, 320.0, 1, vec![]);
        let two_col = book_page_estimate(100_000, 0.5, 330, 18.0, 1.9, 1280.0, 800.0, 48.0, 2, vec![]);
        assert!(two_col.total_pages < one_col.total_pages);
    }

    #[test]
    fn current_page_is_monotonic_and_bounded() {
        let samples = vec![SectionPageSample { units: 9_000, page_count: 21 }];
        let mut prev = 0;
        for step in 0..=100 {
            let f = step as f64 / 100.0;
            let est = book_page_estimate(90_000, f, 300, 18.0, 1.9, 390.0, 844.0, 24.0, 1, samples.clone());
            assert!(est.current_page >= 1 && est.current_page <= est.total_pages);
            assert!(est.current_page >= prev);
            prev = est.current_page;
        }
        let end = book_page_estimate(90_000, 1.0, 300, 18.0, 1.9, 390.0, 844.0, 24.0, 1, samples);
        assert_eq!(end.current_page, end.total_pages);
        assert_eq!(end.remaining_minutes, 0);
    }

    #[test]
    fn handles_zero_and_non_finite_inputs_safely() {
        let empty = book_page_estimate(0, f64::NAN, 0, f64::NAN, -1.0, 0.0, 0.0, -5.0, 0, vec![]);
        assert_eq!(empty.total_pages, 1);
        assert_eq!(empty.current_page, 1);
        assert_eq!(empty.remaining_minutes, 0);

        let fallback = book_page_estimate(45_000, 0.25, 0, 18.0, 1.9, 0.0, 0.0, 0.0, 1, vec![]);
        assert_eq!(fallback.total_pages, 100);
        assert_eq!(fallback.current_page, 26);
        assert!(fallback.remaining_minutes > 0);
    }
}
