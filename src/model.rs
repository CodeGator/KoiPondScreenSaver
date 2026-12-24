//! The koi: they school loosely and dart away from drops on the water.

use crate::options::Options;
use std::f32::consts::{PI, TAU};

/// Small xorshift generator; no need for a crate.
struct Rng(u64);

impl Rng {
    fn new(seed: u64) -> Self {
        Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1)
    }

    fn unit(&mut self) -> f32 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 >> 40) as f32 / (1u64 << 24) as f32
    }

    fn range(&mut self, lo: f32, hi: f32) -> f32 {
        lo + (hi - lo) * self.unit()
    }
}

const MAX_FISH: usize = 24;
const MAX_RIPPLES: usize = 8;
// data: [fish count] [ripple count] 0 0, fish x8 [x y hx hy length phase turn variety],
// ripples x4 [x y age strength]
const RIPPLES: usize = 4 + MAX_FISH * 8;
const LEN: usize = RIPPLES + MAX_RIPPLES * 4;
const RIPPLE_LIFE: f32 = 5.0;

struct Koi {
    x: f32,
    y: f32,
    heading: f32,
    speed: f32,
    cruise: f32,
    length: f32,
    phase: f32,
    turn: f32,
    wander: f32,
    fright: f32,
    variety: f32,
}

struct Ripple {
    x: f32,
    y: f32,
    age: f32,
    strength: f32,
}

pub struct Model {
    aspect: f32,
    /// What their swimming is multiplied by.
    pace: f32,
    /// How often drops fall, as a share of what was designed; 0 for never.
    drips: f32,
    fish: Vec<Koi>,
    ripples: Vec<Ripple>,
    rng: Rng,
    next_drop: f32,
    data: Vec<f32>,
}

/// Signed shortest turn from angle `a` to angle `b`.
fn turn_to(a: f32, b: f32) -> f32 {
    (b - a + PI).rem_euclid(TAU) - PI
}

impl Model {
    fn drop_water(&mut self) {
        if self.ripples.len() >= MAX_RIPPLES {
            return;
        }
        let x = self.rng.range(0.1, self.aspect - 0.1);
        let y = self.rng.range(0.1, 0.9);
        // Mostly gentle drips; now and then something big enough to scare.
        let big = self.rng.unit() < 0.3;
        let strength = if big { 1.0 } else { 0.4 };
        self.ripples.push(Ripple {
            x,
            y,
            age: 0.0,
            strength,
        });
        if big {
            for f in &mut self.fish {
                let near = 1.0 - ((f.x - x).hypot(f.y - y) / 0.45);
                f.fright = f.fright.max(near.clamp(0.0, 1.0));
                if near > 0.0 {
                    f.wander = (f.y - y).atan2(f.x - x);
                }
            }
        }
    }

    fn swim(&mut self, dt: f32) {
        let state: Vec<(f32, f32, f32)> = self.fish.iter().map(|f| (f.x, f.y, f.heading)).collect();
        for (i, f) in self.fish.iter_mut().enumerate() {
            f.wander += self.rng.range(-1.0, 1.0) * 1.6 * dt.sqrt() * (1.0 - f.fright);
            let (mut sx, mut sy) = (f.wander.cos(), f.wander.sin());

            for (j, &(x, y, heading)) in state.iter().enumerate() {
                let (dx, dy) = (x - f.x, y - f.y);
                let d = dx.hypot(dy);
                if i == j || d > 0.4 || d < 1e-4 {
                    continue;
                }
                if d < f.length * 0.8 {
                    let push = 2.2 * (1.0 - d / (f.length * 0.8));
                    sx -= dx / d * push;
                    sy -= dy / d * push;
                } else {
                    // Loose schooling: drift closer and line up a little.
                    sx += dx / d * 0.12 + heading.cos() * 0.18;
                    sy += dy / d * 0.12 + heading.sin() * 0.18;
                }
            }

            // Turn back well before the bank.
            let margin = 0.2;
            sx +=
                3.0 * ((margin - f.x).max(0.0) - (f.x - (self.aspect - margin)).max(0.0)) / margin;
            sy += 3.0 * ((margin - f.y).max(0.0) - (f.y - (1.0 - margin)).max(0.0)) / margin;

            let limit = 0.9 + 3.5 * f.fright;
            let turn = turn_to(f.heading, sy.atan2(sx)).clamp(-limit, limit);
            f.heading += turn * dt;
            f.turn += (turn / limit.max(1.0) - f.turn) * (4.0 * dt).min(1.0);

            let goal = f.cruise * (1.0 + 4.0 * f.fright);
            f.speed += (goal - f.speed) * (3.0 * dt).min(1.0);
            f.x += f.heading.cos() * f.speed * dt;
            f.y += f.heading.sin() * f.speed * dt;
            // Tail beats faster when swimming harder.
            f.phase = (f.phase + dt * (1.2 + f.speed / f.length * 9.0)) % TAU;
            f.fright = (f.fright - dt * 0.7).max(0.0);
        }
    }

    fn pack(&mut self) {
        self.data.fill(0.0);
        self.data[0] = self.fish.len() as f32;
        self.data[1] = self.ripples.len() as f32;
        for (f, out) in self.fish.iter().zip(self.data[4..RIPPLES].chunks_mut(8)) {
            let (hy, hx) = f.heading.sin_cos();
            out.copy_from_slice(&[f.x, f.y, hx, hy, f.length, f.phase, f.turn, f.variety]);
        }
        for (r, out) in self.ripples.iter().zip(self.data[RIPPLES..].chunks_mut(4)) {
            out.copy_from_slice(&[r.x, r.y, r.age, r.strength]);
        }
    }

    pub fn new(options: &Options, aspect: f32, seed: u64) -> Self {
        let mut rng = Rng::new(seed);
        let count = (options.koi() as usize).clamp(1, MAX_FISH);
        let fish = (0..count)
            .map(|i| {
                let heading = rng.range(0.0, TAU);
                let length = rng.range(0.13, 0.23);
                let cruise = rng.range(0.035, 0.07);
                Koi {
                    x: rng.range(0.2, aspect - 0.2),
                    y: rng.range(0.2, 0.8),
                    heading,
                    speed: cruise,
                    cruise,
                    length,
                    phase: rng.range(0.0, TAU),
                    turn: 0.0,
                    wander: heading,
                    fright: 0.0,
                    // Whole part picks the colouring, fraction shapes its patches.
                    variety: (i % 5) as f32 + rng.range(0.05, 0.95),
                }
            })
            .collect();
        let mut pond = Model {
            aspect,
            pace: options.pace(),
            drips: options.water_drops(),
            fish,
            ripples: Vec::new(),
            rng,
            next_drop: 3.0,
            data: vec![0.0; LEN],
        };
        pond.pack();
        pond
    }

    pub fn step(&mut self, dt: f32) {
        self.next_drop -= dt * self.drips;
        if self.next_drop <= 0.0 {
            self.drop_water();
            self.next_drop = self.rng.range(1.5, 8.0);
        }
        for r in &mut self.ripples {
            r.age += dt;
        }
        self.ripples.retain(|r| r.age < RIPPLE_LIFE);
        self.swim(dt * self.pace);
        self.pack();
    }

    pub fn data(&self) -> &[f32] {
        &self.data
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_koi_stay_in_the_pond() {
        let mut pond = Model::new(&Options::default(), 2.39, 7);
        for _ in 0..60 * 600 {
            pond.step(1.0 / 60.0);
        }
        for f in &pond.fish {
            assert!(
                (-0.2..2.6).contains(&f.x) && (-0.2..1.2).contains(&f.y),
                "{} {}",
                f.x,
                f.y
            );
        }
    }
}
