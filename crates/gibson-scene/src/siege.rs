//! Independent failures across the skyline. A tower's clock depends only on the city seed,
//! transition number and grid index. Seeking, dropping frames or culling towers cannot change
//! which ones have failed, and each attack and recovery gets a fresh order.

use gibson_types::PaletteMode;

use crate::city::City;

const SIEGE_SALT: u64 = 0x4528_21E6_38D0_1377;
/// Show the intact city for a beat before a standalone attack.
pub(crate) const SIEGE_DELAY: f64 = 2.0;
/// The slowest tower takes this long to change. Short cycles still have distinct failures.
pub(crate) const RAMP_SECONDS: f32 = 0.6;
const MAX_RAMP_FRACTION: f32 = 0.05;
/// Fraction of each period spent changing over, in either direction.
pub(crate) const CYCLE_TRANSITION: f64 = 0.15;

#[derive(Clone, Copy, Debug)]
pub(crate) struct Wave {
    /// Global mix for the floor, haze and pulses. Falls from 1 to 0 during recovery.
    pub(crate) progress: f32,
    ramp: f32,
    transition: u64,
}

pub(crate) struct SiegeSpread {
    seed: u64,
    span: f32,
}

impl SiegeSpread {
    pub(crate) fn new(city: &City, seed: u64) -> Self {
        // Keep the old pacing of roughly 24 seconds on the default grid. Even the smallest
        // city should have time for individual failures, and large grids needn't take a minute.
        Self {
            seed: seed ^ SIEGE_SALT ^ (u64::from(city.grid()) << 32),
            span: (city.grid() as f32 * 0.4).clamp(8.0, 32.0),
        }
    }

    #[cfg(test)]
    pub(crate) fn span(&self) -> f32 {
        self.span
    }

    pub(crate) fn wave(&self, mode: PaletteMode, time: f64, cycle_seconds: f32) -> Wave {
        let (progress, span, transition) = match mode {
            PaletteMode::Normal => (0.0, self.span, 0),
            PaletteMode::Siege => ((time - SIEGE_DELAY) / self.span as f64, self.span, 0),
            PaletteMode::Cycle => {
                let period = f64::from(cycle_seconds.max(1.0));
                let cycle = (time / period).floor() as u64;
                let span = CYCLE_TRANSITION * period;
                let elapsed = (time - cycle as f64 * period) / span;
                let progress = match cycle {
                    0 => 0.0,
                    n if n % 2 == 1 => elapsed,
                    _ => 1.0 - elapsed,
                };
                (progress, span as f32, cycle)
            }
        };
        Wave {
            progress: progress.clamp(0.0, 1.0) as f32,
            ramp: (RAMP_SECONDS / span).min(MAX_RAMP_FRACTION),
            transition,
        }
    }

    pub(crate) fn siege_t(&self, index: u32, wave: Wave) -> f32 {
        if wave.progress == 0.0 || wave.progress == 1.0 {
            return wave.progress;
        }

        // SplitMix64 finalizer. Use disjoint bits for the start time and duration. Reserving
        // the ramp at the end lets even the last straggler settle before the next hold.
        let mut x =
            self.seed ^ wave.transition.wrapping_mul(0x9E37_79B9_7F4A_7C15) ^ u64::from(index);
        x = (x ^ (x >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        x = (x ^ (x >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        x ^= x >> 31;
        let ramp = wave.ramp * (0.45 + 0.55 * (x & 255) as f32 / 255.0);
        let onset = (x >> 40) as f32 / 16_777_216.0 * (1.0 - ramp);
        let u = ((wave.progress - onset) / ramp).clamp(0.0, 1.0);
        u * u * (3.0 - 2.0 * u)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn failures_are_scattered_even_within_a_neighbourhood() {
        let city = City::new(60, 11);
        let spread = SiegeSpread::new(&city, 11);
        let wave = spread.wave(PaletteMode::Siege, SIEGE_DELAY + 12.0, 0.0);
        // At halfway every 10x10 patch should have both colours, with only a handful of
        // towers mid-transition. A radial front would leave entire patches untouched.
        for row in (0..60).step_by(10) {
            for col in (0..60).step_by(10) {
                let mut red = 0;
                let mut blue = 0;
                for i in row..row + 10 {
                    for j in col..col + 10 {
                        let t = spread.siege_t(i * 60 + j, wave);
                        red += usize::from(t == 1.0);
                        blue += usize::from(t == 0.0);
                    }
                }
                assert!(
                    red >= 25 && blue >= 25 && red + blue >= 90,
                    "{red} red, {blue} blue"
                );
            }
        }
    }

    #[test]
    fn repeated_attacks_and_recoveries_shuffle_the_order() {
        let spread = SiegeSpread::new(&City::new(30, 7), 7);
        let mid = |cycle: u32| spread.wave(PaletteMode::Cycle, 40.0 * f64::from(cycle) + 3.0, 40.0);
        for (a, b) in [(1, 2), (1, 3), (2, 4)] {
            let different = (0..900)
                .filter(|&i| (spread.siege_t(i, mid(a)) - spread.siege_t(i, mid(b))).abs() > 0.9)
                .count();
            assert!(different > 300, "only {different} towers changed order");
        }
    }

    #[test]
    fn each_tower_changes_once_per_transition() {
        for grid in [8, 60, 120] {
            let spread = SiegeSpread::new(&City::new(grid, 5), 5);
            for i in 0..grid * grid {
                for (start, end) in [(0.0, 1.0), (1.0, 0.0)] {
                    let cycle = if start == 0.0 { 1.0 } else { 2.0 };
                    let mut prev = start;
                    for step in 0..=100 {
                        let time = 10.0 * cycle + 1.5 * f64::from(step) / 100.0;
                        let t = spread.siege_t(i, spread.wave(PaletteMode::Cycle, time, 10.0));
                        assert!((t - prev) * (end - start) >= 0.0);
                        if step == 0 {
                            assert_eq!(t, start);
                        }
                        prev = t;
                    }
                    assert_eq!(prev, end);
                }
            }
        }
    }
}
