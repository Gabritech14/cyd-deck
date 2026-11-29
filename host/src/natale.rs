//! Speciale natalizio (sperimentale): neve, cappucci sui tasti, lucine, scavatore.
//! Si accende con `[christmas] enabled = true` nella config. Uno script può accenderlo e spegnerlo
//! senza toccare la config scrivendo "on" o "off" in `~/.local/state/cyd-deck/christmas`.

use std::path::PathBuf;
use std::time::{Duration, Instant};

use crate::config::Christmas;
use crate::mixer::Rect;
use crate::render::{Canvas, Rgb};

/// Lato dei riquadri rispediti alla scheda quando cambia qualcosa.
const TILE: u32 = 8;
const MAX_PILE: f32 = 6.0;
const LIGHTS: [Rgb; 5] = [[1.0, 0.30, 0.30], [1.0, 0.82, 0.40], [0.29, 0.87, 0.50], [0.38, 0.65, 0.98], [0.96, 0.45, 0.71]];
const SNOW: Rgb = [0.96, 0.98, 1.0];
const SNOW_SHADE: Rgb = [0.78, 0.86, 0.96];

/// Scavatore rivolto a destra, con Babbo Natale al volante.
const DIGGER: [&str; 11] = [
    ".....SRRRR..............",
    ".....SSSSSS.............",
    "...YYWCCCCWYY...........",
    "...YWCKCCKCWY..YYY......",
    "...YWSSSSSSWY.YY.YY.....",
    ".YYYYYYYYYYYYYY...YY....",
    ".YYYYYYYYYYYYY.....YY...",
    ".yyyyyyyyyyyyy.....YY...",
    ".DDDDDDDDDDDDDD...GGGGG.",
    "DGDDGDDGDDGDDGDD...GGGGS",
    ".DDDDDDDDDDDDDD.....GGGS",
];

struct Flake {
    x: f32,
    y: f32,
    v: f32,
    big: bool,
}

#[derive(Default)]
pub struct Natale {
    opts: Option<Christmas>,
    flakes: Vec<Flake>,
    pile: Vec<f32>,
    digger: Option<f32>,
    frame: u32,
    next: Option<Instant>,
    seed: u32,
    days: Option<i64>,
}

/// Accensione richiesta da fuori, che vince sulla config.
fn switch() -> Option<bool> {
    let path = PathBuf::from(std::env::var_os("HOME")?).join(".local/state/cyd-deck/christmas");
    match std::fs::read_to_string(path).ok()?.trim() {
        "on" => Some(true),
        "off" => Some(false),
        _ => None,
    }
}

fn days_to_christmas() -> Option<i64> {
    let day = |date: &str| -> Option<i64> {
        let o = std::process::Command::new("date").args(["-u", "-d", date, "+%s"]).output().ok()?;
        String::from_utf8_lossy(&o.stdout).trim().parse::<i64>().ok().map(|s| s / 86400)
    };
    let o = std::process::Command::new("date").arg("+%Y-%m-%d").output().ok()?;
    let today = String::from_utf8_lossy(&o.stdout).trim().to_string();
    let n = day(&format!("{}-12-25", today.get(..4)?))? - day(&today)?;
    (n >= 0).then_some(n)
}

impl Natale {
    /// Applica config e interruttore; `true` se è cambiato qualcosa e lo schermo va ridisegnato.
    pub fn reload(&mut self, cfg: &Christmas) -> bool {
        let opts = switch().unwrap_or(cfg.enabled).then(|| Christmas {
            enabled: true,
            flakes: cfg.flakes.min(80),
            fps: cfg.fps.clamp(1, 15),
            ..*cfg
        });
        if opts == self.opts {
            return false;
        }
        if opts.is_some() {
            eprintln!("{}", tr!("speciale natalizio acceso (sperimentale)"));
        }
        self.opts = opts;
        self.flakes.clear();
        self.pile.clear();
        self.digger = None;
        self.days = days_to_christmas();
        true
    }

    /// Salta l'attesa tra un fotogramma e l'altro (anteprima).
    pub fn next_frame_now(&mut self) {
        self.next = None;
    }

    pub fn active(&self) -> bool {
        self.opts.is_some()
    }

    /// Nome della pagina nella barra, con i giorni che mancano.
    pub fn title(&self, page: &str) -> String {
        match (self.opts, self.days) {
            (Some(o), Some(0)) if o.countdown => tr!("{} · Buon Natale!", page),
            (Some(o), Some(n)) if o.countdown => tr!("{} · {} gg a Natale", page, n),
            _ => page.to_string(),
        }
    }

    fn rand(&mut self, max: f32) -> f32 {
        // xorshift: basta e avanza per far cadere la neve
        let mut s = self.seed.max(1);
        s ^= s << 13;
        s ^= s >> 17;
        s ^= s << 5;
        self.seed = s;
        (s % 10_000) as f32 / 10_000.0 * max
    }

    /// `true` quando è ora del fotogramma successivo (e fa avanzare la scena).
    pub fn step(&mut self, w: u32, h: u32) -> bool {
        let Some(o) = self.opts else { return false };
        let now = Instant::now();
        if self.next.is_some_and(|t| now < t) {
            return false;
        }
        self.next = Some(now + Duration::from_millis(1000 / o.fps as u64));
        self.frame = self.frame.wrapping_add(1);
        if self.frame % (o.fps * 600) == 0 {
            self.days = days_to_christmas();
        }
        self.pile.resize(w as usize, 0.0);
        while self.flakes.len() < o.flakes {
            let f = Flake { x: self.rand(w as f32), y: self.rand(h as f32), v: 1.0 + self.rand(2.2), big: self.rand(1.0) < 0.3 };
            self.flakes.push(f);
        }
        for i in 0..self.flakes.len() {
            let drift = self.rand(2.0) - 1.0;
            let f = &mut self.flakes[i];
            f.y += f.v;
            f.x = (f.x + drift + w as f32) % w as f32;
            let col = (f.x as usize).min(w as usize - 1);
            if f.y >= h as f32 - 1.0 - self.pile[col] {
                if o.snow_pile {
                    self.heap(col, 1.5);
                }
                let x = self.rand(w as f32);
                self.flakes[i].x = x;
                self.flakes[i].y = 0.0;
            }
        }
        if o.snow_pile {
            for _ in 0..4 {
                let col = self.rand(w as f32) as usize;
                self.heap(col, 0.9);
            }
        }
        match self.digger {
            Some(x) => {
                let x = x + 40.0 / o.fps as f32;
                // pala via tutto fino alla benna
                let end = (x + 24.0).clamp(0.0, w as f32) as usize;
                for v in &mut self.pile[..end] {
                    if *v > 0.0 {
                        *v = 0.0;
                    }
                }
                self.digger = (x < w as f32).then_some(x);
            }
            None if o.digger && self.pile.iter().sum::<f32>() / w as f32 > 3.5 => self.digger = Some(-24.0),
            None => {}
        }
        true
    }

    fn heap(&mut self, col: usize, amount: f32) {
        for (d, k) in [0.3, 0.6, 0.9, 1.0, 0.9, 0.6, 0.3].into_iter().enumerate() {
            if let Some(v) = (col + d).checked_sub(3).and_then(|j| self.pile.get_mut(j)) {
                *v = (*v + amount * k).min(MAX_PILE);
            }
        }
    }

    /// Strato di decorazioni da sovrapporre allo schermo; vuoto se il Natale è spento.
    pub fn layer(&self, w: u32, h: u32, keys: &[Rect], radius: f32) -> Vec<Option<Rgb>> {
        let Some(o) = self.opts else { return Vec::new() };
        let mut out = vec![None; (w * h) as usize];
        let mut put = |x: i32, y: i32, c: Rgb| {
            if x >= 0 && y >= 0 && x < w as i32 && y < h as i32 {
                out[(y as u32 * w + x as u32) as usize] = Some(c);
            }
        };
        // cappucci di neve che seguono gli angoli arrotondati
        for k in keys {
            let r = radius.min(k.w as f32 / 2.0);
            for dx in 0..k.w {
                let edge = (dx as f32 + 0.5).min(k.w as f32 - dx as f32 - 0.5);
                let curve = if edge < r { r - (r * r - (r - edge) * (r - edge)).sqrt() } else { 0.0 };
                if curve > 5.0 {
                    continue;
                }
                let wave = ((dx + k.x * 3) as f32 * 0.23).sin() + ((dx + k.y) as f32 * 0.57).sin() * 0.6;
                let thick = (3.0 + wave - curve * 0.35).round().max(1.0) as i32;
                let top = k.y as i32 + curve.round() as i32 - 1;
                for dy in 0..thick {
                    put((k.x + dx) as i32, top + dy, if dy + 1 == thick { SNOW_SHADE } else { SNOW });
                }
            }
        }
        if o.lights {
            for x in 0..w as i32 {
                put(x, ((x % 40) as f32 / 40.0 * std::f32::consts::PI).sin().round() as i32, [0.12, 0.30, 0.18]);
            }
            let blink = self.frame / o.fps.div_ceil(2).max(1);
            for i in 0..w / 20 {
                let (x, c) = ((i * 20 + 10) as i32, LIGHTS[i as usize % LIGHTS.len()]);
                let c = if (i + 5 - blink % 5) % 5 < 3 { c } else { c.map(|v| v * 0.35) };
                for (dx, dy) in [(0, 1), (1, 1), (-1, 2), (0, 2), (1, 2), (2, 2), (-1, 3), (0, 3), (1, 3), (2, 3), (0, 4), (1, 4)] {
                    put(x + dx, dy, c);
                }
            }
        }
        for (x, &v) in self.pile.iter().enumerate() {
            for dy in 0..v.round() as i32 {
                put(x as i32, h as i32 - 1 - dy, if dy == 0 { SNOW_SHADE } else { SNOW });
            }
        }
        if let Some(x) = self.digger {
            let bounce = (self.frame % 2) as i32;
            for (row, line) in DIGGER.iter().enumerate() {
                for (col, ch) in line.chars().enumerate() {
                    let c = match ch {
                        'Y' => [1.0, 0.77, 0.19],
                        'y' => [0.85, 0.60, 0.07],
                        'D' => [0.14, 0.15, 0.17],
                        'G' => [0.50, 0.56, 0.61],
                        'W' => [0.75, 0.90, 1.0],
                        'C' => [0.96, 0.76, 0.62],
                        'K' => [0.17, 0.09, 0.06],
                        'R' => [0.84, 0.15, 0.24],
                        'S' => [1.0, 1.0, 1.0],
                        _ => continue,
                    };
                    let shake = if row < 8 { bounce } else { 0 };
                    put(x as i32 + col as i32, h as i32 - DIGGER.len() as i32 + row as i32 - shake, c);
                }
            }
        }
        for f in &self.flakes {
            let (x, y) = (f.x as i32, f.y as i32);
            put(x, y, SNOW);
            if f.big {
                put(x + 1, y, SNOW);
                put(x, y + 1, SNOW);
                put(x + 1, y + 1, SNOW_SHADE);
            } else {
                put(x, y + 1, SNOW_SHADE);
            }
        }
        out
    }
}

/// Mette il nuovo strato sul canvas e restituisce i rettangoli da rispedire.
pub fn swap(canvas: &mut Canvas, layer: Vec<Option<Rgb>>) -> Vec<Rect> {
    let (w, h) = (canvas.w, canvas.h);
    let old = std::mem::replace(&mut canvas.layer, layer);
    let mut dirty = Vec::new();
    for ty in (0..h).step_by(TILE as usize) {
        let th = TILE.min(h - ty);
        let mut run: Option<Rect> = None;
        for tx in (0..w).step_by(TILE as usize) {
            let tw = TILE.min(w - tx);
            let changed = (ty..ty + th).any(|y| {
                let (a, b) = ((y * w + tx) as usize, (y * w + tx + tw) as usize);
                old.get(a..b) != canvas.layer.get(a..b)
            });
            match (&mut run, changed) {
                (Some(r), true) => r.w += tw,
                (None, true) => run = Some(Rect { x: tx, y: ty, w: tw, h: th }),
                (_, false) => dirty.extend(run.take()),
            }
        }
        dirty.extend(run);
    }
    dirty
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_changed_tiles_are_sent() {
        let mut c = Canvas::new(32, 16);
        let mut layer = vec![None; 32 * 16];
        assert!(swap(&mut c, layer.clone()).len() == 2, "da vuoto cambia tutto");
        assert!(swap(&mut c, layer.clone()).is_empty());
        layer[9 * 32 + 9] = Some(SNOW);
        layer[9 * 32 + 17] = Some(SNOW);
        let d = swap(&mut c, layer);
        assert_eq!(d.len(), 1);
        assert_eq!((d[0].x, d[0].y, d[0].w, d[0].h), (8, 8, 16, 8));
    }
}
