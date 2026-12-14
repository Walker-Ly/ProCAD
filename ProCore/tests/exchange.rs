use procore::{datum::*, exchange::*, relay::*};
use std::sync::atomic::AtomicBool;
fn build(recipe: Recipe, position: V3) -> Scene {
    let node = Node {
        id: 1,
        pose: Placement {
            origin: position,
            ..Placement::default()
        },
        recipe,
    };
    Scene::evaluate(vec![node], None, &AtomicBool::new(false), 1).unwrap()
}
fn read_float(v: &[u8], i: usize) -> f64 {
    f32::from_le_bytes(v[i..i + 4].try_into().unwrap()) as f64
}
#[test]
fn stl_little_endian_geometry() {
    let size = V3::new(12., 8., 9.);
    let scene = build(Recipe::Block(size), V3::ZERO);
    let bytes = export(&scene, &[1], Format::Stl, 0.05).unwrap();
    assert_eq!(u32::from_le_bytes(bytes[80..84].try_into().unwrap()), 12);
    assert_eq!(bytes.len(), 84 + 12 * 50);
    let mut vol = 0.;
    for tri in bytes[84..].as_chunks::<50>().0 {
        let xyz = |i| {
            V3::new(
                read_float(tri, i),
                read_float(tri, i + 4),
                read_float(tri, i + 8),
            )
        };
        let (normal, a, b, c) = (xyz(0), xyz(12), xyz(24), xyz(36));
        assert_eq!((b - a).cross(c - a).unit().unwrap(), normal);
        vol += a.dot(b.cross(c)) / 6.;
    }
    assert_eq!(vol, 864.);
    let far = build(Recipe::Block(size), V3::X * 9e8);
    assert!(export(&far, &[1], Format::Stl, 0.1).is_err());
    assert!(export(&scene, &[0], Format::Stl, 0.1).is_err());
}
#[test]
fn step_consumes_planar_geometry_and_obj_welds() {
    let size = V3::new(12., 8., 9.);
    let scene = build(Recipe::Block(size), V3::ZERO);
    let text = String::from_utf8(export(&scene, &[1], Format::Step, 0.).unwrap()).unwrap();
    assert_eq!(text.matches("=FACE_SURFACE(").count(), 6);
    assert_eq!(text.matches("=CARTESIAN_POINT(").count(), 8);
    assert_eq!(text.matches("=FACETED_BREP(").count(), 1);
    let obj = String::from_utf8(export(&scene, &[1], Format::Obj, 0.1).unwrap()).unwrap();
    assert_eq!(obj.lines().filter(|s| s.starts_with("v ")).count(), 8);
    assert_eq!(obj.lines().filter(|s| s.starts_with("vn ")).count(), 24);
    assert_eq!(obj.lines().filter(|s| s.starts_with("f ")).count(), 12);
    let round = build(Recipe::Fillet(size, 1.), V3::ZERO);
    assert!(export(&round, &[1], Format::Step, 0.).is_err());
    let a = export(&round, &[1], Format::Stl, 0.1).unwrap();
    let b = export(&round, &[1], Format::Stl, 0.001).unwrap();
    assert!(a.len() < b.len());
}

#[test]
fn checked_prism_roundtrip() {
    use procore::prism;
    let profile = vec![
        V2::ZERO,
        V2::new(4., 0.),
        V2::new(4., 2.),
        V2::new(1., 2.),
        V2::new(1., 6.),
        V2::new(0., 6.),
    ];
    for recipe in [
        Recipe::Block(V3::new(12., 10., 6.)),
        Recipe::Chamfer(V3::new(20., 30., 6.), 2.),
        Recipe::Profile {
            points: profile,
            rules: vec![],
            method: Method::Extrude { height: 6. },
        },
    ] {
        let scene = build(recipe, V3::new(5., 10., 3.));
        let stl = export(&scene, &[1], Format::Stl, 0.01).unwrap();
        let step = export(&scene, &[1], Format::Step, 0.01).unwrap();
        for p in [prism::stl(&stl).unwrap(), prism::step(&step).unwrap()] {
            assert_eq!(p.z, 3.);
            assert_eq!(p.height, 6.);
            let b = procore::forge::Solid::extrude(
                p.points,
                p.height,
                Placement {
                    origin: V3::Z * p.z,
                    ..Placement::default()
                },
            )
            .unwrap();
            assert_eq!(b.volume(), scene.bodies[0].solid.volume());
        }
        let corrupt: Vec<_> = stl.iter().copied().skip(1).collect();
        assert!(prism::stl(&corrupt).is_err());
        let non_mm = String::from_utf8(step)
            .unwrap()
            .replace(".MILLI.", ".KILO.");
        assert!(prism::step(non_mm.as_bytes()).is_err());
    }
    let tapered = build(Recipe::Shell(V3::new(10., 10., 8.), 2.), V3::ZERO);
    assert!(prism::stl(&export(&tapered, &[1], Format::Stl, 0.1).unwrap()).is_err());
    assert!(prism::step(&export(&tapered, &[1], Format::Step, 0.1).unwrap()).is_err());
}
