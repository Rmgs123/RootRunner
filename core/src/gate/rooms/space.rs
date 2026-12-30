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

/// Look names and sizes by kind, in the shape item_put expects them back.
pub(super) fn looks() -> Value {
    let mut kinds = serde_json::Map::new();
    for (name, size) in STOCK {
        let (kind, look) = name.split_once('/').expect("fixed table");
        kinds.entry(kind).or_insert_with(|| json!({}))[look] = json!(size);
    }
    Value::Object(kinds)
}

pub(super) fn size(kind: &str, look: &str) -> Option<[i32; 3]> {
    STOCK
        .iter()
        .find(|(k, _)| k.split_once('/') == Some((kind, look)))
        .map(|(_, size)| *size)
}

#[derive(Clone)]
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

// Keep both ways clear, even if a neighbouring project appears later.
const WAYS: [(&str, [f64; 3], [f64; 3]); 3] = [
    ("вход в комнату", [0., 1100., 4350.], [650., 1100., 650.]),
    (
        "дверь в соседнюю комнату",
        [5850., 1100., -2300.],
        [650., 1100., 750.],
    ),
    (
        "табличку соседней двери",
        [6300., 1550., -1020.],
        [200., 370., 530.],
    ),
];

pub(super) const HINT: &str = "Floor x -6500..6500, z -5000..5000, height 3600. mm is the centre of the footprint, y=0. \
    Yaw 0 faces +z, 90 +x, 180 -z, 270 -x. Look wall: y is the centre height, back wall z=-5000 yaw 0, left x=-6500 yaw 90, \
    front z=5000 yaw 180, right x=6500 yaw 270. looks = kind: look: [width, height, depth]. \
    Select one bare project for free slots [x,y,z,yaw]: they fit together and keep screens and breakers in sight. \
    Bound items show the source name themselves.";

pub(super) fn ways() -> Value {
    WAYS.iter()
        .map(|(_, c, h)| json!({"x":[c[0]-h[0],c[0]+h[0]],"z":[c[2]-h[2],c[2]+h[2]]}))
        .collect()
}

#[derive(Clone)]
struct Thing {
    id: String,
    body: Box3,
    /// The place in front of a wall item where people stand to see or use it.
    sight: Option<Box3>,
}

impl Thing {
    fn new(id: &str, kind: &str, look: &str, pose: Pose) -> Self {
        let wall = look == "wall";
        let dim = size(kind, look).unwrap_or([800; 3]);
        let front = match kind {
            "screen" => 1800,
            _ => 900,
        };
        Self {
            id: id.into(),
            body: Box3::new(dim, wall, pose),
            sight: wall.then(|| Box3::new([dim[0], dim[1], front], true, pose)),
        }
    }
    fn hides(&self, other: &Self) -> bool {
        other.sight.as_ref().is_some_and(|s| s.overlaps(&self.body))
    }
}

pub(super) struct Space(Vec<Thing>);
impl Space {
    pub fn new<'a>(items: impl Iterator<Item = &'a Item>) -> Self {
        Self(
            items
                .map(|i| Thing::new(&i.id, &i.kind, &i.look, i.pose))
                .collect(),
        )
    }

    /// Says what exactly is wrong, so that the next attempt is not a guess.
    pub fn fits(&self, kind: &str, look: &str, pose: Pose) -> Result<(), String> {
        if size(kind, look).is_none() {
            let known = looks();
            return Err(match known[kind].as_object() {
                Some(looks) => format!(
                    "Нет вида look={look:?} у kind={kind:?}. Есть: {}.",
                    looks.keys().cloned().collect::<Vec<_>>().join(", ")
                ),
                None => format!(
                    "Нет предмета kind={kind:?}. Есть: {}.",
                    known
                        .as_object()
                        .into_iter()
                        .flat_map(|k| k.keys().cloned())
                        .collect::<Vec<_>>()
                        .join(", ")
                ),
            });
        }
        let [x, y, z] = pose.position_mm;
        let wall = look == "wall";
        if pose.yaw_deg >= 360 || !pose.yaw_deg.is_multiple_of(15) {
            return Err("Поворот yaw — от 0 до 345 с шагом 15.".into());
        }
        if wall
            && !matches!(
                (x, z, pose.yaw_deg),
                (_, -5000, 0) | (-6500, _, 90) | (_, 5000, 180) | (6500, _, 270)
            )
        {
            return Err("Настенный предмет висит на стене: z=-5000 yaw 0, x=-6500 yaw 90, z=5000 yaw 180 или x=6500 yaw 270.".into());
        }
        if !wall && y != 0 {
            return Err("Напольный предмет стоит на полу: y=0.".into());
        }
        let thing = Thing::new("", kind, look, pose);
        let b = &thing.body;
        for (i, (axis, low, high)) in [("x", -6500., 6500.), ("y", 0., 3600.), ("z", -5000., 5000.)]
            .into_iter()
            .enumerate()
        {
            if b.center[i] - b.half[i] < low - 0.01 || b.center[i] + b.half[i] > high + 0.01 {
                // Wall items are given by their back, floor items by their base.
                let shift = f64::from(pose.position_mm[i]) - b.center[i];
                return Err(format!(
                    "Не помещается в комнату: при этом повороте {axis} — от {} до {}.",
                    (low + b.half[i] + shift).ceil(),
                    (high - b.half[i] + shift).floor()
                ));
            }
        }
        let span = |b: &Box3| {
            format!(
                "x {:.0}..{:.0}, z {:.0}..{:.0}",
                b.center[0] - b.half[0],
                b.center[0] + b.half[0],
                b.center[2] - b.half[2],
                b.center[2] + b.half[2]
            )
        };
        for (name, center, half) in WAYS {
            let way = Box3 { center, half };
            if b.overlaps(&way) {
                return Err(format!(
                    "Перекрывает {name}: {}. Предмет занимает {}.",
                    span(&way),
                    span(b)
                ));
            }
        }
        if let Some(other) = self.0.iter().find(|o| b.overlaps(&o.body)) {
            return Err(format!(
                "Место занято предметом {}: {}. Новый занимает {}.",
                other.id,
                span(&other.body),
                span(b)
            ));
        }
        Ok(())
    }

    /// Placed, but one of the two can no longer be seen or reached.
    pub fn hidden(&self, id: &str, kind: &str, look: &str, pose: Pose) -> Vec<String> {
        let new = Thing::new(id, kind, look, pose);
        self.0
            .iter()
            .filter_map(|old| {
                let (front, back) = match (new.hides(old), old.hides(&new)) {
                    (true, _) => (&new, old),
                    (_, true) => (old, &new),
                    _ => return None,
                };
                Some(format!("{} заслоняет {}", front.id, back.id))
            })
            .collect()
    }

    pub fn free(&self) -> Value {
        // Along the given walls, back to the wall.
        let walls = |yaws: &[u16], along: &[i32], y: i32, off: i32| {
            let mut out = Vec::new();
            for &yaw in yaws {
                for &a in along {
                    let mm = match yaw {
                        0 => [a, y, off - 5000],
                        90 => [off - 6500, y, a],
                        180 => [a, y, 5000 - off],
                        _ => [6500 - off, y, a],
                    };
                    out.push((mm, yaw));
                }
            }
            out
        };
        let wide = [-4500, -1500, 1500, 4500, -3000, 0, 3000];
        let floor: Vec<_> = (-6..=6).map(|n| n * 1000).collect();
        let step: Vec<_> = (-7..=7).map(|n| n * 600).collect();
        let middle = [-3000, 0, 3000]
            .into_iter()
            .flat_map(|x| [([x, 0, 1000], 0), ([x, 0, 2600], 180)]);
        let corners = [
            [-6120, 0, 4600],
            [6120, 0, 4600],
            [-6120, 0, -4600],
            [6120, 0, -4600],
        ];
        let mut out = serde_json::Map::new();
        // Screens and breakers take the walls first, the rest keeps them in sight.
        let mut taken = Space(self.0.clone());
        for (name, most, list) in [
            ("screen/wall", 6, walls(&[0, 180, 90, 270], &wide, 1700, 0)),
            ("breaker/wall", 6, walls(&[270], &step, 1400, 0)),
            ("plant/tall", 4, corners.map(|mm| (mm, 0)).to_vec()),
            ("rack/tall", 6, walls(&[90, 270], &floor, 0, 560)),
            ("cabinet/shelves", 4, walls(&[180, 270, 90], &floor, 0, 350)),
            ("sofa/double", 3, middle.collect()),
        ] {
            let (kind, look) = name.split_once('/').expect("fixed table");
            let mut slots = Vec::new();
            for (position_mm, yaw_deg) in list {
                let pose = Pose {
                    position_mm,
                    yaw_deg,
                };
                if slots.len() < most
                    && taken.fits(kind, look, pose).is_ok()
                    && taken.hidden("", kind, look, pose).is_empty()
                {
                    let [x, y, z] = position_mm;
                    slots.push([x, y, z, i32::from(yaw_deg)]);
                    taken.0.push(Thing::new("", kind, look, pose));
                }
            }
            out.insert(name.into(), json!(slots));
        }
        Value::Object(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pose(position_mm: [i32; 3], yaw_deg: u16) -> Pose {
        Pose {
            position_mm,
            yaw_deg,
        }
    }

    #[test]
    fn protects_doorways_walls_and_furniture() {
        let mut room = Space(Vec::new());
        let why = |room: &Space, kind, look, at, yaw| room.fits(kind, look, pose(at, yaw));
        for (at, reason) in [
            ([0, 0, 4300], "Перекрывает вход"),
            ([5500, 0, -2300], "Перекрывает дверь"),
            ([6180, 0, -1000], "Перекрывает табличку"),
            ([6400, 0, 500], "x — от -6180 до 6180"),
            ([0, 20, 0], "y=0"),
        ] {
            let error = why(&room, "rack", "tall", at, 0).unwrap_err();
            assert!(error.contains(reason), "{error}");
        }
        let wall = [0, 1700, -5000];
        assert!(why(&room, "screen", "wall", wall, 180).is_err());
        assert!(why(&room, "screen", "wall", wall, 0).is_ok());
        let high = why(&room, "screen", "wall", [0, 3300, -5000], 0).unwrap_err();
        assert!(high.contains("y — от 715 до 2885"), "{high}");
        room.0
            .push(Thing::new("r1", "rack", "tall", pose([0; 3], 45)));
        let busy = why(&room, "rack", "tall", [700, 0, 0], 0).unwrap_err();
        assert!(busy.contains("предметом r1"), "{busy}");
        assert!(why(&room, "rack", "tall", [1500, 0, 0], 0).is_ok());
    }

    #[test]
    fn unknown_furniture_names_the_choice() {
        let room = Space(Vec::new());
        let error = room
            .fits("plant/tall", "tall", pose([0; 3], 0))
            .unwrap_err();
        assert!(
            error.contains("plant") && error.contains("breaker"),
            "{error}"
        );
        let error = room
            .fits("plant", "plant/tall", pose([0; 3], 0))
            .unwrap_err();
        assert!(error.contains("pot, tall"), "{error}");
        assert_eq!(looks()["rack"]["tall"], json!([640, 2080, 920]));
    }

    #[test]
    fn free_slots_fit_and_leave_screens_in_sight() {
        let mut room = Space(Vec::new());
        for round in 0..3 {
            let free = room.free();
            let mut filled = Space(room.0.clone());
            for (name, slots) in free.as_object().unwrap() {
                let (kind, look) = name.split_once('/').unwrap();
                let slots = slots.as_array().unwrap();
                assert!(slots.len() > 1 || round > 0, "{name} {free}");
                for slot in slots {
                    let n = |i: usize| slot[i].as_i64().unwrap() as i32;
                    let at = pose([n(0), n(1), n(2)], n(3) as u16);
                    // Every slot of the answer may be used at once.
                    assert_eq!(filled.fits(kind, look, at), Ok(()));
                    assert!(filled.hidden("n", kind, look, at).is_empty());
                    filled.0.push(Thing::new("n", kind, look, at));
                }
            }
            let slot = &free["screen/wall"][0];
            let n = |i: usize| slot[i].as_i64().unwrap() as i32;
            let at = pose([n(0), n(1), n(2)], n(3) as u16);
            room.0
                .push(Thing::new(&format!("s{round}"), "screen", "wall", at));
        }
        let front = pose([-4500, 0, -3800], 0);
        assert_eq!(room.hidden("r", "rack", "tall", front), ["r заслоняет s0"]);
    }
}
