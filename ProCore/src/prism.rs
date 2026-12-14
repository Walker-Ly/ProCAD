//! Exchange import. Prove that an oriented source boundary describes a
//! single vertical simple prism before reconstructing an editable sketch.
//! No curve recovery, projection, gap welding or mesh-to-solid fallback.
use crate::{
    Error, Result,
    boundary::Builder,
    datum::*,
    forge::Solid,
    profile::{MAX_PROFILE, Profile},
    require,
};
use std::collections::HashMap;
const MAX_BYTES: usize = 16 * 1024 * 1024;
const MAX_LOOPS: usize = 32_768;

#[derive(Debug)]
pub struct Prism {
    pub points: Vec<V2>,
    pub z: f64,
    pub height: f64,
}
#[derive(Default)]
struct Source {
    points: HashMap<[u64; 3], u32>,
    boundary: Builder,
    faces: usize,
}
fn key(x: f64) -> u64 {
    if x == 0. { 0 } else { x.to_bits() }
}
impl Source {
    fn add(&mut self, vertices: &[V3], normal: V3) -> Result<()> {
        self.faces += 1;
        require(
            self.faces <= MAX_LOOPS && (3..=MAX_PROFILE).contains(&vertices.len()),
            "Unsupported face count or size.",
        )?;
        require(
            normal.valid() && vertices.iter().all(|p| p.valid()),
            "Invalid coordinates in CAD file.",
        )?;
        let mut ids = Vec::with_capacity(vertices.len());
        for &p in vertices {
            let id = *self
                .points
                .entry([key(p.x), key(p.y), key(p.z)])
                .or_insert_with(|| {
                    let i = self.boundary.vertices.len() as u32;
                    self.boundary.vertices.push(p);
                    i
                });
            ids.push(id);
        }
        require(self.points.len() <= 65_536, "Too many source vertices.")?;
        let mut cross = V3::ZERO;
        for edge in vertices[1..].windows(2) {
            cross += (edge[0] - vertices[0]).cross(edge[1] - vertices[0]);
        }
        let n = cross.unit()?;
        require(
            normal == V3::ZERO || n.dot(normal.unit()?) > 1. - 1e-5,
            "Face orientation conflicts with the declared normal.",
        )?;
        if vertices.len() > 3 {
            let x = (vertices[1] - vertices[0]).unit()?;
            let y = n.cross(x);
            Profile::new(
                vertices
                    .iter()
                    .map(|p| {
                        let d = *p - vertices[0];
                        V2::new(d.dot(x), d.dot(y))
                    })
                    .collect(),
            )?;
        }
        self.boundary.face(ids);
        Ok(())
    }
    fn check(self) -> Result<Prism> {
        let b = self.boundary.finish()?;
        let bounds = b.bounds();
        let (z, top) = (bounds.lo.z, bounds.hi.z);
        require(
            b.shells() == 1 && b.vertices().iter().all(|v| v.z == z || v.z == top),
            "Only a single closed vertical prism with two Z levels is supported.",
        )?;
        let v = |id: u32| b.vertices()[id as usize];
        let mut next = vec![u32::MAX; b.vertices().len()];
        let mut start = None;
        let mut count = 0;
        let mut areas = [Sum::default(); 2];
        let mut caps = vec![false; b.faces().len()];
        for (i, f) in b.faces().iter().enumerate() {
            let is_top = b.loop_of(f).all(|idx| v(idx).z == top);
            let is_base = b.loop_of(f).all(|idx| v(idx).z == z);
            if is_top || is_base {
                require(
                    if is_top {
                        f.normal.z > 0.
                    } else {
                        f.normal.z < 0.
                    },
                    "Inverted prism cap.",
                )?;
                areas[usize::from(is_top)].add(f.area);
                caps[i] = true;
            }
        }
        for e in b.half_edges() {
            let twin = b.half_edges()[e.twin as usize];
            if caps[e.face as usize] && !caps[twin.face as usize] && v(e.start).z == top {
                require(
                    next[e.start as usize] == u32::MAX,
                    "Multiple contours at the same corner.",
                )?;
                next[e.start as usize] = twin.start;
                count += 1;
                start = Some(start.map_or(e.start, |a: u32| a.min(e.start)));
            }
        }
        require(
            (3..=MAX_PROFILE).contains(&count),
            "Missing or excessive prism perimeter.",
        )?;
        let start = start.ok_or(Error::new("Missing upper prism contour."))?;
        let mut current = start;
        let mut outline = Vec::with_capacity(count);
        for i in 0..count {
            require(
                current != u32::MAX && (i == 0 || current != start),
                "Prism must have one simple boundary without holes.",
            )?;
            outline.push(v(current).xy());
            current = next[current as usize];
        }
        require(current == start, "Open prism outline.")?;
        let p = Profile::new(outline)?;
        let points = p.points();
        let mut indices = HashMap::with_capacity(count);
        let xy_key = |p: V2| [key(p.x), key(p.y)];
        for (i, pt) in points.iter().enumerate() {
            indices.insert(xy_key(*pt), i);
        }
        let mut panels = vec![Sum::default(); count];
        for (i, f) in b.faces().iter().enumerate() {
            if caps[i] {
                continue;
            }
            require(f.count == 3 || f.count == 4, "Invalid prism side.")?;
            let mut a = None;
            let mut c = None;
            for id in b.loop_of(f) {
                let idx = *indices
                    .get(&xy_key(v(id).xy()))
                    .ok_or(Error::new("Nonvertical edge or tapered part."))?;
                if a.is_none() {
                    a = Some(idx);
                }
                if Some(idx) != a {
                    require(
                        c.is_none() || c == Some(idx),
                        "Side crosses multiple perimeter edges.",
                    )?;
                    c = Some(idx);
                }
            }
            let (Some(mut j), Some(mut k)) = (a, c) else {
                return Err(Error::new("Degenerate prism side."));
            };
            if (k + 1) % count == j {
                std::mem::swap(&mut j, &mut k);
            }
            let d = points[k] - points[j];
            require(
                (j + 1) % count == k && f.normal.xy().dot(-d.perp().unit()?) > 1. - 1e-10,
                "Incorrectly oriented or crossed prism panel.",
            )?;
            panels[j].add(f.area);
        }
        // The cap triangles all have the same signed orientation and the
        // half-edge cancellation leaves one simple perimeter. Their winding
        // is consequently exactly one inside the perimeter and zero outside.
        let height = top - z;
        let agrees = |a: f64, b: f64| (a - b).abs() <= b * 1e-9 + bounds.tol().powi(2);
        require(
            areas.iter().all(|a| agrees(a.get(), p.area())),
            "Source cap coverage mismatch.",
        )?;
        for (i, a) in panels.iter().enumerate() {
            require(
                agrees(
                    a.get(),
                    height * (points[(i + 1) % count] - points[i]).len(),
                ),
                "Source side coverage mismatch.",
            )?;
        }
        let pose = Placement {
            origin: V3::Z * z,
            ..Placement::default()
        };
        let body = Solid::extrude(points.to_vec(), height, pose)?;
        b.check_volume(body.volume())?;
        require(
            agrees(b.area(), body.area()),
            "Rebuilt boundary area mismatch.",
        )?;
        Ok(Prism {
            points: p.into_points(),
            z,
            height,
        })
    }
}

fn parse_f64(v: &str) -> Result<f64> {
    v.parse::<f64>()
        .ok()
        .filter(|&x| valid(x))
        .ok_or(Error::new("Invalid number in CAD file."))
}
fn vector<'a>(words: &mut impl Iterator<Item = &'a str>) -> Result<V3> {
    let mut number = || parse_f64(words.next().ok_or(Error::new("Incomplete coordinates."))?);
    Ok(V3::new(number()?, number()?, number()?))
}
pub fn stl(data: &[u8]) -> Result<Prism> {
    require(data.len() <= MAX_BYTES, "STL exceeds 16 MB.")?;
    let mut source = Source::default();
    if data.len() >= 84 {
        let n = u32::from_le_bytes(data[80..84].try_into().unwrap()) as usize;
        if data.len() == 84 + n * 50 {
            require(n <= MAX_LOOPS, "STL exceeds 32,768 triangles.")?;
            for triangle in data[84..].as_chunks::<50>().0 {
                let f = |i| f32::from_le_bytes(triangle[i..i + 4].try_into().unwrap()) as f64;
                let xyz = |i| V3::new(f(i), f(i + 4), f(i + 8));
                source.add(&[xyz(12), xyz(24), xyz(36)], xyz(0))?;
            }
            return source.check();
        }
    }
    let text = std::str::from_utf8(data)
        .map_err(|_| Error::new("Unknown STL encoding or incorrect binary triangle count."))?;
    let mut lines = text.lines().map(str::trim).filter(|s| !s.is_empty());
    let has = |line: Option<&str>, key: &str| {
        line.and_then(|s| s.split_ascii_whitespace().next()) == Some(key)
    };
    require(has(lines.next(), "solid"), "Expected ASCII or binary STL.")?;
    let mut ended = false;
    while let Some(row) = lines.next() {
        if has(Some(row), "endsolid") {
            ended = true;
            break;
        }
        let mut words = row.split_ascii_whitespace();
        require(
            words.next() == Some("facet") && words.next() == Some("normal"),
            "Expected facet normal.",
        )?;
        let normal = vector(&mut words)?;
        require(
            words.next().is_none()
                && lines
                    .next()
                    .is_some_and(|v| v.split_ascii_whitespace().eq(["outer", "loop"])),
            "Invalid STL loop.",
        )?;
        let mut vertices = [V3::ZERO; 3];
        for v in &mut vertices {
            let mut words = lines.next().unwrap_or("").split_ascii_whitespace();
            require(words.next() == Some("vertex"), "Missing STL vertex.")?;
            *v = vector(&mut words)?;
            require(words.next().is_none(), "Unexpected STL vertex attributes.")?;
        }
        require(
            lines.next() == Some("endloop") && lines.next() == Some("endfacet"),
            "Truncated STL facet.",
        )?;
        source.add(&vertices, normal)?;
    }
    require(
        ended && lines.next().is_none(),
        "Expected one complete STL solid.",
    )?;
    source.check()
}

// Deliberately narrow Part 21 reader. No mapped items, local placements,
// multiple shape representations, holes, implicit units or advanced surfaces.
struct Entities<'a>(HashMap<u32, &'a str>);
fn reference(raw: &str) -> Result<u32> {
    raw.strip_prefix('#')
        .and_then(|s| s.parse().ok())
        .ok_or(Error::new("Invalid STEP reference."))
}
fn group(s: &str) -> Result<&str> {
    s.strip_prefix('(')
        .and_then(|s| s.strip_suffix(')'))
        .ok_or(Error::new("Expected STEP parameter list."))
}
fn after_name(s: &str) -> Result<&str> {
    let (_, rest) = s
        .strip_prefix('\'')
        .and_then(|v| v.split_once("',"))
        .ok_or(Error::new("Expected STEP entity name."))?;
    Ok(rest)
}
fn refs(s: &str) -> Result<Vec<u32>> {
    group(s)?.split(',').map(reference).collect()
}
impl<'a> Entities<'a> {
    fn entity(&self, id: u32, ty: &str) -> Result<&'a str> {
        let raw = self
            .0
            .get(&id)
            .ok_or(Error::new("Undefined STEP entity."))?;
        let argument = raw
            .strip_prefix(ty)
            .ok_or(Error::new("Unexpected STEP entity type."))?;
        group(argument)
    }
    fn sole(&self, ty: &str) -> Result<u32> {
        let mut matches = self
            .0
            .iter()
            .filter(|(_, s)| s.split_once('(').is_some_and(|(name, _)| name == ty));
        let (&id, _) = matches.next().ok_or(Error::new(
            "Expected one directly placed FACETED_BREP in mm.",
        ))?;
        require(
            matches.next().is_none(),
            "STEP import supports one body and one shape representation.",
        )?;
        Ok(id)
    }
    fn vector(&self, id: u32, ty: &str) -> Result<V3> {
        let mut values = group(after_name(self.entity(id, ty)?)?)?.split(',');
        let v = vector(&mut values)?;
        require(values.next().is_none(), "Expected STEP vector in 3D.")?;
        Ok(v)
    }
    fn face(&self, id: u32) -> Result<(Vec<V3>, V3)> {
        let raw = after_name(self.entity(id, "FACE_SURFACE")?)?;
        let mut fields = raw.split(',');
        let border = reference(group(fields.next().unwrap_or(""))?)?;
        let surface = reference(fields.next().unwrap_or(""))?;
        require(
            fields.next() == Some(".T.") && fields.next().is_none(),
            "STEP face must use its natural plane orientation.",
        )?;
        let bound = after_name(self.entity(border, "FACE_OUTER_BOUND")?)?;
        let ring = reference(
            bound
                .strip_suffix(",.T.")
                .ok_or(Error::new("Reversed STEP boundary not supported."))?,
        )?;
        let ids = refs(after_name(self.entity(ring, "POLY_LOOP")?)?)?;
        require(
            (3..=MAX_PROFILE).contains(&ids.len()),
            "Invalid STEP loop size.",
        )?;
        let points = ids
            .into_iter()
            .map(|id| self.vector(id, "CARTESIAN_POINT"))
            .collect::<Result<Vec<_>>>()?;
        let axis = reference(after_name(self.entity(surface, "PLANE")?)?)?;
        let mut placement = after_name(self.entity(axis, "AXIS2_PLACEMENT_3D")?)?.split(',');
        let anchor = self.vector(
            reference(placement.next().unwrap_or(""))?,
            "CARTESIAN_POINT",
        )?;
        let normal = self
            .vector(reference(placement.next().unwrap_or(""))?, "DIRECTION")?
            .unit()?;
        let tangent = self
            .vector(reference(placement.next().unwrap_or(""))?, "DIRECTION")?
            .unit()?;
        let tol = tolerance(anchor.max_abs());
        require(
            placement.next().is_none()
                && tangent.cross(normal).len() > ANGLE_TOL
                && points
                    .iter()
                    .all(|p| (*p - anchor).dot(normal).abs() <= tol),
            "STEP loop does not lie on its declared plane.",
        )?;
        Ok((points, normal))
    }
}
pub fn step(data: &[u8]) -> Result<Prism> {
    require(
        data.len() <= MAX_BYTES && data.is_ascii(),
        "Expected ASCII Part 21 STEP up to 16 MB.",
    )?;
    let text: String = data
        .iter()
        .filter(|c| !c.is_ascii_whitespace())
        .map(|c| char::from(c.to_ascii_uppercase()))
        .collect();
    require(
        text.starts_with("ISO-10303-21;HEADER;")
            && text.ends_with("ENDSEC;END-ISO-10303-21;")
            && !text.contains("/*"),
        "Unsupported STEP header, comments or incomplete file.",
    )?;
    let (_, tail) = text
        .split_once("ENDSEC;DATA;")
        .ok_or(Error::new("Missing STEP data section."))?;
    let raw = tail
        .strip_suffix("ENDSEC;END-ISO-10303-21;")
        .ok_or(Error::new("Incomplete STEP data section."))?;
    let mut db = Entities(HashMap::new());
    let mut units = 0;
    let mut face_count = 0;
    for row in raw.split_terminator(';') {
        let (label, entity) = row
            .split_once('=')
            .ok_or(Error::new("Malformed STEP statement."))?;
        let id = reference(label)?;
        require(
            id != 0 && db.0.len() < 250000 && db.0.insert(id, entity).is_none(),
            "Duplicate or excessive STEP entities.",
        )?;
        let name = entity
            .split_once('(')
            .ok_or(Error::new("Missing STEP parameters."))?
            .0;
        match name {
            "" if entity.contains("LENGTH_UNIT(") => {
                require(
                    entity == "(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT(.MILLI.,.METRE.))",
                    "STEP requires explicit millimeter units.",
                )?;
                units += 1;
            }
            "" => require(
                entity.starts_with("(NAMED_UNIT(")
                    || entity.starts_with("(GEOMETRIC_REPRESENTATION_CONTEXT("),
                "Unsupported complex STEP entity.",
            )?,
            "APPLICATION_CONTEXT"
            | "APPLICATION_PROTOCOL_DEFINITION"
            | "PRODUCT"
            | "PRODUCT_CONTEXT"
            | "PRODUCT_DEFINITION_FORMATION_WITH_SPECIFIED_SOURCE"
            | "PRODUCT_DEFINITION_FORMATION"
            | "PRODUCT_DEFINITION_CONTEXT"
            | "PRODUCT_DEFINITION"
            | "PRODUCT_DEFINITION_SHAPE"
            | "UNCERTAINTY_MEASURE_WITH_UNIT"
            | "SHAPE_DEFINITION_REPRESENTATION"
            | "FACETED_BREP_SHAPE_REPRESENTATION"
            | "FACETED_BREP"
            | "CLOSED_SHELL"
            | "FACE_OUTER_BOUND"
            | "POLY_LOOP"
            | "CARTESIAN_POINT"
            | "PLANE"
            | "DIRECTION"
            | "AXIS2_PLACEMENT_3D" => {}
            "FACE_SURFACE" => face_count += 1,
            _ => {
                return Err(Error::new(
                    "Unsupported STEP entity. Import one planar FACETED_BREP prism with POLY_LOOP bounds.",
                ));
            }
        }
    }
    require(units == 1, "Missing or ambiguous STEP millimeter units.")?;
    let representation = db.sole("FACETED_BREP_SHAPE_REPRESENTATION")?;
    let body = db.sole("FACETED_BREP")?;
    let raw = after_name(db.entity(representation, "FACETED_BREP_SHAPE_REPRESENTATION")?)?;
    let (items, ctx) = raw
        .rsplit_once(',')
        .ok_or(Error::new("Malformed STEP representation."))?;
    let context =
        db.0.get(&reference(ctx)?)
            .ok_or(Error::new("Missing STEP context."))?;
    require(
        context.contains("GEOMETRIC_REPRESENTATION_CONTEXT(3)") && refs(items)? == [body],
        "Expected one direct 3D STEP body.",
    )?;
    let shell = reference(after_name(db.entity(body, "FACETED_BREP")?)?)?;
    require(
        db.sole("CLOSED_SHELL")? == shell,
        "Wrong STEP shell reference.",
    )?;
    let faces = refs(after_name(db.entity(shell, "CLOSED_SHELL")?)?)?;
    require(
        faces.len() == face_count && face_count <= MAX_LOOPS,
        "Unexpected or excessive STEP faces.",
    )?;
    let mut source = Source::default();
    for id in faces {
        let (vertices, normal) = db.face(id)?;
        source.add(&vertices, normal)?;
    }
    source.check()
}
