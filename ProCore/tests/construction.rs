use procore::{datum::*, facet::Mesh, forge::*};
use std::sync::atomic::AtomicBool;
#[test]
fn door_window_and_beam_reference() {
    let flag = AtomicBool::new(false);
    let door = Opening {
        start: 350.,
        width: 900.,
        sill: 0.,
        height: 2100.,
    };
    let window = Opening {
        start: 1800.,
        width: 1500.,
        sill: 800.,
        height: 1300.,
    };
    let size = V3::new(4000., 150., 2700.);
    for angle in [0., 0.7, std::f64::consts::FRAC_PI_2] {
        let p = Placement {
            origin: V3::new(3000., -6000., 20.),
            angle,
            scale: 1.,
        };
        let wall = Solid::wall(size, &[door, window], p, &flag).unwrap();
        let net = 4000. * 2700. - 900. * 2100. - 1500. * 1300.;
        assert!((wall.volume() - net * 150.).abs() < 1e-5);
        assert_eq!(wall.planar().unwrap().shells(), 1);
        Mesh::build(&wall, 0.05).unwrap();
        let beam = Solid::girder(V3::new(4000., 200., 350.), 9., 18., p, &flag).unwrap();
        assert!((beam.volume() - (2. * 200. * 18. + 314. * 9.) * 4000.).abs() < 1e-5);
        Mesh::build(&beam, 0.05).unwrap();
    }
    for bad in [
        Opening {
            start: 1250.,
            ..window
        },
        Opening {
            start: 1100.,
            ..window
        },
        Opening {
            width: 2300.,
            ..window
        },
        Opening {
            sill: -1.,
            ..window
        },
    ] {
        assert!(Solid::wall(size, &[door, bad], Placement::default(), &flag).is_err());
    }
}
#[test]
fn cornice_has_exact_trim_profile() {
    let size = V3::new(3000., 70., 110.);
    let solid = Solid::crown(size, Placement::default()).unwrap();
    assert_eq!(solid.bounds().span(), size);
    assert!(solid.volume() < size.x * size.y * size.z);
    assert_eq!(solid.planar().unwrap().faces().len(), 13);
    Mesh::build(&solid, 0.05).unwrap();
}

#[test]
fn clash_clearance_and_rotated_members() {
    use procore::relay::*;
    let flag = AtomicBool::new(false);
    let block = |id, x, angle| Node {
        id,
        pose: Placement {
            origin: V3::X * x,
            angle,
            scale: 1.,
        },
        recipe: Recipe::Block(V3::new(2., 2., 1.)),
    };
    let test = |other| {
        let s = Scene::evaluate(vec![block(1, 0., 0.), other], None, &flag, 1).unwrap();
        s.clashes(&[1, 1], &flag).unwrap()
    };
    assert!(test(block(2, 2., 0.)).pairs.is_empty());
    assert_eq!(test(block(2, 1., 0.)).pairs[0].volume, 2.);
    let angle = std::f64::consts::FRAC_PI_4;
    let report = test(block(2, 0., angle));
    assert!((report.pairs[0].volume - 8. * (2f64.sqrt() - 1.)).abs() < 1e-10);
    let c = test(Node {
        id: 2,
        pose: Placement::default(),
        recipe: Recipe::Cylinder {
            radius: 2.,
            height: 2.,
            bore: 0.,
        },
    });
    assert_eq!(c.excluded, vec![1]);
    assert_eq!(test(block(2, 2. - 1e-9, 0.)).unresolved, 1);
    let door = Opening {
        start: 1500.,
        width: 1000.,
        sill: 0.,
        height: 2000.,
    };
    let wall = Node {
        id: 1,
        pose: Placement::default(),
        recipe: Recipe::Wall(V3::new(4000., 150., 2700.), vec![door]),
    };
    let mut through = block(2, 0., 0.);
    through.recipe = Recipe::Block(V3::new(800., 1000., 1800.));
    let mut into = through.clone();
    into.id = 3;
    into.pose.origin.x = 1200.;
    let scene = Scene::evaluate(vec![wall, through, into], None, &flag, 1).unwrap();
    let report = scene.clashes(&[1, 1, 1], &flag).unwrap();
    assert_eq!(report.pairs.len(), 1);
    assert_eq!(report.pairs[0].volume, 800. * 150. * 1800.);
    assert!(scene.clashes(&[1, 1, 0], &flag).unwrap().pairs.is_empty());
    assert!(scene.clashes(&[1, 1, 1], &AtomicBool::new(true)).is_err());
}
#[test]
fn room_area_rejects_open_boundaries_and_retains_islands() {
    use procore::relay::*;
    let make = |id, x, y, w, d| Node {
        id,
        pose: Placement {
            origin: V3::new(x, y, 0.),
            ..Placement::default()
        },
        recipe: Recipe::Wall(V3::new(w, d, 2.), vec![]),
    };
    let mut nodes = vec![
        make(1, 0., -3., 10., 1.),
        make(2, 0., 3., 10., 1.),
        make(3, -4.5, 0., 1., 5.),
        make(4, 4.5, 0., 1., 5.),
    ];
    let scene = |n| Scene::evaluate(n, None, &AtomicBool::new(false), 1).unwrap();
    let model = scene(nodes.clone());
    let rooms = model.rooms(&[1; 4]).unwrap();
    assert_eq!(rooms.len(), 1);
    assert_eq!(
        (rooms[0].area, rooms[0].perimeter, rooms[0].loop_xy.len()),
        (40., 26., 4)
    );
    assert!(model.rooms(&[0, 1, 1, 1]).unwrap().is_empty());
    nodes.push(make(5, 0., 0., 1., 2.));
    let rooms = scene(nodes.clone()).rooms(&[1; 5]).unwrap();
    assert_eq!(
        (rooms[0].area, rooms[0].perimeter, rooms[0].loop_xy.len()),
        (38., 32., 0)
    );
    nodes[4] = make(5, 0., 0., 1., 5.);
    assert_eq!(scene(nodes.clone()).rooms(&[1; 5]).unwrap().len(), 2);
    nodes[3].pose.angle = 0.4;
    assert!(scene(nodes).rooms(&[1; 5]).is_err());
}

#[test]
fn pitched_panels_are_closed_prisms_with_exact_build_up() {
    let size = V3::new(9100., 6400., 1350.);
    let thickness = 158.;
    for pose in [
        Placement::default(),
        Placement {
            origin: V3::new(45100., -80100., 3200.),
            angle: 0.724,
            scale: 1.25,
        },
    ] {
        for gable in [true, false] {
            let roof = Solid::pitched(size, thickness, gable, pose).unwrap();
            let sloped = size.y.hypot(size.z * if gable { 2. } else { 1. });
            let area =
                2. * (size.x * (sloped + thickness) + size.y * thickness) * pose.scale.powi(2);
            let volume = size.x * size.y * thickness * pose.scale.powi(3);
            assert!((roof.volume() / volume - 1.).abs() < 1e-12);
            assert!((roof.area() / area - 1.).abs() < 1e-12);
            assert_eq!(roof.planar().unwrap().shells(), 1);
            assert_eq!(
                roof.planar().unwrap().faces().len(),
                if gable { 8 } else { 6 }
            );
            Mesh::build(&roof, 0.05).unwrap();
        }
        let end = Solid::gable_end(size, pose).unwrap();
        assert!(
            (end.volume() / (0.5 * size.x * size.y * size.z * pose.scale.powi(3)) - 1.).abs()
                < 1e-12
        );
        assert_eq!(end.planar().unwrap().faces().len(), 5);
        for t in [-2., 0., 1e-15, f64::NAN, f64::INFINITY] {
            assert!(Solid::pitched(size, t, true, pose).is_err());
        }
    }
}

#[test]
fn planting_envelope_preserves_spread_and_trunk() {
    let pose = Placement::default();
    for shrub in [false, true] {
        let size = V3::new(2000., 2000., 3000.);
        let plant = Solid::planting(size, shrub, pose).unwrap();
        assert_eq!(plant.bounds().span(), size);
        let cylinder = std::f64::consts::PI * 1e6 * 3000.;
        let expected = if shrub {
            0.7096680593333333
        } else {
            0.41534672613333334
        };
        assert!((plant.volume() / cylinder - expected).abs() < 1e-11);
        assert!(!plant.is_orthogonal());
        assert!(Solid::planting(V3::new(2000., 2200., 3000.), shrub, pose).is_err());
        assert!(Solid::planting(V3::new(2000., 2000., 0.), shrub, pose).is_err());
        Mesh::build(&plant, 0.5).unwrap();
    }
}

#[test]
fn distant_roof_cannot_lose_its_rise() {
    let pose = Placement {
        origin: V3::new(0., 0., 9e8),
        scale: 0.01,
        angle: 0.,
    };
    for gable in [true, false] {
        assert!(Solid::pitched(V3::new(100., 100., 1e-6), 1., gable, pose).is_err());
    }
}
