//! Exchange. STEP consumes the construction boundary directly. STL/OBJ are
//! explicitly approximated surface exports with a separate chord tolerance.
use crate::{Error, Result, datum::*, facet::Mesh, relay::Scene, require};
use std::{collections::HashMap, fmt::Write, time::SystemTime};
const LIMIT: usize = 256 * 1024 * 1024;
#[derive(Clone, Copy, PartialEq)]
pub enum Format {
    Stl,
    Obj,
    Step,
}

pub fn export(scene: &Scene, mask: &[u8], kind: Format, tolerance: f64) -> Result<Vec<u8>> {
    require(
        mask.len() == scene.bodies.len() && mask.iter().any(|x| *x != 0),
        "Choose at least one body to export.",
    )?;
    if kind == Format::Step {
        return step(scene, mask);
    }
    require(
        tolerance >= ABS_TOL && valid(tolerance),
        "Specify a positive chord tolerance in mm.",
    )?;
    let mut bytes = Vec::new();
    let mut count = 0_u32;
    let mut offset = 1;
    if kind == Format::Stl {
        bytes.resize(84, 0);
        let header = b"ProCAD | ProCore | mm | tessellated solids";
        bytes[..header.len()].copy_from_slice(header);
    } else {
        bytes.extend_from_slice(b"# ProCAD | units mm\n");
    }
    for (i, b) in scene.bodies.iter().enumerate() {
        if mask[i] == 0 {
            continue;
        }
        let fine;
        let mesh = if b.solid.planar().is_some() {
            &b.mesh
        } else {
            fine = Mesh::build(&b.solid, tolerance)?;
            &fine
        };
        if kind == Format::Stl {
            let triangles = mesh.indices.len() / 3;
            require(
                bytes.len() + triangles * 50 <= LIMIT,
                "STL exceeds the 256 MB export limit.",
            )?;
            count += triangles as u32;
            bytes.reserve(triangles * 50);
            let mut welded = HashMap::with_capacity(mesh.vertices.len());
            for v in &mesh.vertices {
                let absolute = std::array::from_fn::<_, 3, _>(|j| {
                    (mesh.origin.axis(j) + v.position[j] as f64) as f32
                });
                let key = absolute.map(|x| if x == 0. { 0 } else { x.to_bits() });
                if let Some(prior) = welded.insert(key, v.position) {
                    require(
                        prior == v.position,
                        "STL float coordinates collapse distinct vertices. Move the part closer to the origin.",
                    )?;
                }
            }
            for t in 0..triangles {
                let original = mesh.triangle(t);
                let [a, b, c] = original
                    .map(|p| V3::new(p.x as f32 as f64, p.y as f32 as f64, p.z as f32 as f64));
                let normal = (b - a).cross(c - a).unit()?;
                require(
                    normal.dot((original[1] - original[0]).cross(original[2] - original[0])) > 0.,
                    "STL rounding inverted a triangle.",
                )?;
                for p in [normal, a, b, c] {
                    for v in [p.x, p.y, p.z] {
                        bytes.extend_from_slice(&(v as f32).to_le_bytes());
                    }
                }
                bytes.extend_from_slice(&[0, 0]);
            }
        } else {
            let mut text = format!("o Body_{}\n", i + 1);
            // Weld shared positions across normal seams, preserving separate
            // per-corner normal indices through OBJ's independent index spaces.
            let mut lookup = HashMap::with_capacity(mesh.vertices.len());
            let mut ids = Vec::with_capacity(mesh.vertices.len());
            for v in &mesh.vertices {
                let key = v.position.map(|x| if x == 0. { 0 } else { x.to_bits() });
                let id = *lookup.entry(key).or_insert_with(|| {
                    let [x, y, z] = v.position;
                    let p = mesh.origin + V3::new(x as f64, y as f64, z as f64);
                    writeln!(text, "v {} {} {}", p.x, p.y, p.z).unwrap();
                    let id = offset;
                    offset += 1;
                    id
                });
                ids.push(id);
            }
            for v in &mesh.vertices {
                let [x, y, z] = v.normal;
                writeln!(text, "vn {x} {y} {z}").unwrap();
            }
            for t in mesh.indices.as_chunks::<3>().0 {
                text.push('f');
                for &i in t {
                    write!(text, " {}//{}", ids[i as usize], i + count + 1).unwrap();
                }
                text.push('\n');
            }
            count += mesh.vertices.len() as u32;
            require(
                bytes.len() + text.len() <= LIMIT,
                "OBJ exceeds the 256 MB export limit.",
            )?;
            bytes.extend_from_slice(text.as_bytes());
        }
    }
    if kind == Format::Stl {
        bytes[80..84].copy_from_slice(&count.to_le_bytes());
    }
    Ok(bytes)
}

struct Writer {
    text: String,
    next: u32,
}
impl Writer {
    fn add(&mut self, entity: String) -> u32 {
        let id = self.next;
        self.next += 1;
        writeln!(self.text, "#{id}={entity};").unwrap();
        id
    }
    fn vector(&mut self, ty: &str, p: V3) -> u32 {
        self.add(format!("{ty}('',({:.16E},{:.16E},{:.16E}))", p.x, p.y, p.z))
    }
}
fn refs(ids: &[u32]) -> String {
    let mut out = String::new();
    for (i, id) in ids.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        write!(out, "#{id}").unwrap();
    }
    out
}
fn timestamp() -> Result<String> {
    let seconds = SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .map_err(|_| Error::new("System date before 1970."))?
        .as_secs();
    let mut days = seconds / 86400;
    let mut year = 1970;
    let leap = |y| y % 4 == 0 && (y % 100 != 0 || y % 400 == 0);
    loop {
        let length = if leap(year) { 366 } else { 365 };
        if days < length {
            break;
        }
        days -= length;
        year += 1;
        require(year < 10000, "Unsupported system date.")?;
    }
    let mut month = 1;
    for length in [
        31,
        if leap(year) { 29 } else { 28 },
        31,
        30,
        31,
        30,
        31,
        31,
        30,
        31,
        30,
        31,
    ] {
        if days < length {
            break;
        }
        days -= length;
        month += 1;
    }
    Ok(format!(
        "{year:04}-{month:02}-{:02}T{:02}:{:02}:{:02}Z",
        days + 1,
        seconds / 3600 % 24,
        seconds / 60 % 60,
        seconds % 60
    ))
}
fn step(scene: &Scene, mask: &[u8]) -> Result<Vec<u8>> {
    let mut writer=Writer{next:16,text:format!("ISO-10303-21;
HEADER;
FILE_DESCRIPTION(('ProCAD planar solids'),'2;1');
FILE_NAME('ProCAD.step','{}',('ProCAD'),('ProCAD'),'ProCore Exchange','ProCAD','');
FILE_SCHEMA(('AUTOMOTIVE_DESIGN'));
ENDSEC;
DATA;
#1=APPLICATION_CONTEXT('core data for automotive mechanical design processes');
#2=APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,#1);
#3=PRODUCT_CONTEXT('',#1,'mechanical');
#4=PRODUCT('ProCAD','ProCAD','',(#3));
#5=PRODUCT_DEFINITION_FORMATION_WITH_SPECIFIED_SOURCE('','',#4,.NOT_KNOWN.);
#6=PRODUCT_DEFINITION_CONTEXT('part definition',#1,'design');
#7=PRODUCT_DEFINITION('design','',#5,#6);
#8=PRODUCT_DEFINITION_SHAPE('','',#7);
#9=(LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.));
#10=(NAMED_UNIT(*) PLANE_ANGLE_UNIT() SI_UNIT($,.RADIAN.));
#11=(NAMED_UNIT(*) SI_UNIT($,.STERADIAN.) SOLID_ANGLE_UNIT());
#12=UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-7),#9,'distance_accuracy_value','');
#13=(GEOMETRIC_REPRESENTATION_CONTEXT(3) GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#12)) GLOBAL_UNIT_ASSIGNED_CONTEXT((#9,#10,#11)) REPRESENTATION_CONTEXT('','3D'));
#14=SHAPE_DEFINITION_REPRESENTATION(#8,#15);
",timestamp()?)};
    let mut items = Vec::new();
    for (i, body) in scene.bodies.iter().enumerate() {
        if mask[i] == 0 {
            continue;
        }
        let b = body.solid.planar().ok_or(
            Error::new(
                "STEP export accepts planar solids only. Choose one planar body or export a mesh.",
            )
            .at(i),
        )?;
        require(b.shells()==1,"STEP requires one connected shell per body. Enclosed voids and disconnected shells are unsupported.").map_err(|e|e.at(i))?;
        let points: Vec<_> = b
            .vertices()
            .iter()
            .map(|&p| writer.vector("CARTESIAN_POINT", p))
            .collect();
        let mut faces = Vec::with_capacity(b.faces().len());
        for face in b.faces() {
            let vertices: Vec<_> = b.loop_of(face).map(|v| v as usize).collect();
            let loop_ids: Vec<_> = vertices.iter().map(|&i| points[i]).collect();
            let ring = writer.add(format!("POLY_LOOP('',({}))", refs(&loop_ids)));
            let bound = writer.add(format!("FACE_OUTER_BOUND('',#{ring},.T.)"));
            let n = writer.vector("DIRECTION", face.normal);
            let tangent = (b.vertices()[vertices[1]] - b.vertices()[vertices[0]]).unit()?;
            let x = writer.vector("DIRECTION", tangent);
            let axis = writer.add(format!("AXIS2_PLACEMENT_3D('',#{},#{n},#{x})", loop_ids[0]));
            let plane = writer.add(format!("PLANE('',#{axis})"));
            faces.push(writer.add(format!("FACE_SURFACE('',(#{bound}),#{plane},.T.)")));
            require(
                writer.text.len() <= LIMIT,
                "STEP exceeds the 256 MB export limit.",
            )?;
        }
        let shell = writer.add(format!("CLOSED_SHELL('',({}))", refs(&faces)));
        items.push(writer.add(format!("FACETED_BREP('Body {}',#{shell})", i + 1)));
    }
    writeln!(
        writer.text,
        "#15=FACETED_BREP_SHAPE_REPRESENTATION('',({}),#13);\nENDSEC;\nEND-ISO-10303-21;",
        refs(&items)
    )
    .unwrap();
    Ok(writer.text.into_bytes())
}
