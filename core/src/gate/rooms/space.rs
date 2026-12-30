//! Millimetres, as in the wire format. Match bare_room.gd and the local
//! footprints in world/items. Rotated bounds are intentionally conservative.
use crate::agent::{Item, Pose};
use serde_json::{Value, json};

const STOCK: &[(&str, [i32; 3])] = &[
    ("screen/wall", [2500, 1430, 110]),
    ("screen/stand", [1440, 1900, 640]),
    ("screen/desk", [1440, 1380, 760]),
    ("rack/tall", [640, 2080, 920]),
    ("rack/half", [620, 1240, 720]),
    ("cabinet/shelves", [960, 1860, 500]),
    ("cabinet/tank", [840, 1880, 560]),
    ("breaker/wall", [580, 840, 280]),
    ("table/work", [1400, 740, 760]),
    ("table/round", [900, 740, 900]),
    ("chair/wood", [480, 860, 500]),
    ("chair/office", [600, 980, 600]),
    ("sofa/double", [1660, 860, 880]),
    ("sofa/armchair", [940, 860, 880]),
    ("plant/tall", [660, 1620, 660]),
    ("plant/pot", [500, 780, 500]),
    ("lamp/floor", [440, 1680, 440]),
    ("lamp/arch", [460, 1940, 760]),
    ("divider/slats", [1500, 1960, 340]),
    ("divider/panel", [1500, 1720, 340]),
];

pub(super) fn looks() -> Vec<&'static str> {
    STOCK.iter().map(|(name, _)| *name).collect()
}

pub(super) fn size(kind: &str, look: &str) -> Option<[i32; 3]> {
    STOCK
        .iter()
        .find(|(k, _)| k.split_once('/') == Some((kind, look)))
        .map(|(_, size)| *size)
}

struct Box3 {
    center: [f64; 3],
    half: [f64; 3],
}

impl Box3 {
    fn new([w, h, d]: [i32; 3], wall: bool, pose: Pose) -> Self {
        let [mut x, mut y, mut z] = pose.position_mm.map(f64::from);
        let (sin, cos) = f64::from(pose.yaw_deg).to_radians().sin_cos();
        let [a, b, c] = [w, h, d].map(|v| f64::from(v) / 2.);
        if wall {
            x += sin * c;
            z += cos * c;
        } else {
            y += b;
        }
        Self {
            center: [x, y, z],
            half: [
                cos.abs() * a + sin.abs() * c,
                b,
                sin.abs() * a + cos.abs() * c,
            ],
        }
    }
    fn overlaps(&self, other: &Self) -> bool {
        (0..3)
            .all(|i| (self.center[i] - other.center[i]).abs() + 0.01 < self.half[i] + other.half[i])
    }
}

pub(super) struct Space(Vec<Box3>);
impl Space {
    pub fn new<'a>(items: impl Iterator<Item = &'a Item>) -> Self {
        // Keep both ways clear, even if a neighbouring project appears later.
        let mut occupied = vec![
            Box3 {
                center: [0., 1100., 4350.],
                half: [650., 1100., 650.],
            },
            Box3 {
                center: [5850., 1100., -2300.],
                half: [650., 1100., 750.],
            },
        ];
        for i in items {
            occupied.push(Box3::new(
                size(&i.kind, &i.look).unwrap_or([800; 3]),
                i.look == "wall",
                i.pose,
            ));
        }
        Self(occupied)
    }

    pub fn fits(&self, kind: &str, look: &str, pose: Pose) -> bool {
        let Some(dim) = size(kind, look) else {
            return false;
        };
        let [x, y, z] = pose.position_mm;
        let wall = look == "wall";
        if pose.yaw_deg >= 360 || !pose.yaw_deg.is_multiple_of(15) {
            return false;
        }
        if wall {
            if !matches!(
                (x, z, pose.yaw_deg),
                (_, -5000, 0) | (-6500, _, 90) | (_, 5000, 180) | (6500, _, 270)
            ) {
                return false;
            }
        } else if y != 0 {
            return false;
        }
        let b = Box3::new(dim, wall, pose);
        let inside = [6500., 1800., 5000.].iter().enumerate().all(|(i, max)| {
            let origin = if i == 1 { 1800. } else { 0. };
            (b.center[i] - origin).abs() + b.half[i] <= max + 0.01
        });
        inside && !self.0.iter().any(|other| b.overlaps(other))
    }

    pub fn free(&self) -> Value {
        let mut floor = Vec::new();
        let mut wall = Vec::new();
        for x in [-4500, -1500, 1500, 4500] {
            for z in [-3200, 0, 3200] {
                let pose = Pose {
                    position_mm: [x, 0, z],
                    yaw_deg: 0,
                };
                if self.fits("rack", "tall", pose) {
                    floor.push([x, 0, z, 0]);
                }
            }
            for (z, yaw) in [(-5000, 0), (5000, 180)] {
                let pose = Pose {
                    position_mm: [x, 1700, z],
                    yaw_deg: yaw,
                };
                if self.fits("screen", "wall", pose) {
                    wall.push([x, 1700, z, i32::from(yaw)]);
                }
            }
        }
        json!({"rack/tall":floor,"screen/wall":wall})
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn protects_doorways_walls_and_furniture() {
        let mut room = Space::new(std::iter::empty());
        let pose = |position_mm, yaw_deg| Pose {
            position_mm,
            yaw_deg,
        };
        for at in [[0, 0, 4300], [6000, 0, -2300], [6400, 0, 500], [0, 20, 0]] {
            assert!(!room.fits("rack", "tall", pose(at, 0)));
        }
        assert!(!room.fits("screen", "wall", pose([0, 1700, -5000], 180)));
        assert!(room.fits("screen", "wall", pose([0, 1700, -5000], 0)));
        room.0
            .push(Box3::new([640, 2080, 920], false, pose([0; 3], 45)));
        assert!(!room.fits("rack", "tall", pose([700, 0, 0], 0)));
        assert!(room.fits("rack", "tall", pose([1500, 0, 0], 0)));
    }
}
