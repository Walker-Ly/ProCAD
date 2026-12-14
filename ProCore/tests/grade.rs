use procore::{datum::*, facet::Mesh, grade::Grid};
use std::sync::atomic::AtomicBool;
fn ramp(rows: usize, columns: usize) -> Grid {
    let points = (0..rows * columns)
        .map(|i| {
            let x = (i % columns) as f64 / (columns - 1) as f64;
            V2::new(0., x * 1000. - 500.)
        })
        .collect();
    Grid {
        rows,
        columns,
        elevations: points,
        size: V3::new(10000., 6000., 500.),
        proposed: true,
    }
}
fn check(a: f64, b: f64) {
    assert!((a - b).abs() < 1e-8_f64 * b.abs().max(1.), "{a} != {b}")
}
#[test]
fn crossing_ramp_has_balanced_banks() {
    let flag = AtomicBool::new(false);
    for grid in [ramp(2, 2), ramp(3, 5), ramp(19, 11), ramp(41, 41)] {
        let p = Placement::default();
        let terrain = grid.solid(p, &flag).unwrap();
        let study = grid.study(p, 250., &flag).unwrap();
        check(terrain.volume(), 60e9);
        check(study.stats.cut, 7.5e9);
        check(study.stats.fill, 7.5e9);
        check(study.stats.maximum_grade, 0.1);
        check(study.stats.footprint, 60e6);
        check(study.stats.area, 60e6_f64 * 1.01_f64.sqrt());
        assert_eq!(terrain.planar().unwrap().shells(), 1);
        Mesh::build(&terrain, 1.).unwrap();
        let zero = study
            .contours
            .iter()
            .filter(|c| c.elevation == 0.)
            .map(|l| (l.b - l.a).len())
            .sum::<f64>();
        check(zero, 6000.);
        for line in study.contours {
            check(line.elevation, line.a.x / 10.);
            check(line.elevation, line.b.x / 10.);
        }
    }
}
#[test]
fn oblique_survey_cut_fill_and_analytic_intersection() {
    let c = AtomicBool::new(false);
    let mut grid = ramp(2, 2);
    // Only the southern triangle has a positive corner, producing a smaller
    // triangle with 1/4 of its area and 1/3 its peak average change.
    grid.elevations = vec![V2::new(0., -100.); 4];
    grid.elevations[1].y = 100.;
    let pose = Placement {
        angle: 0.45,
        scale: 2.,
        origin: V3::new(45000., 74000., 2200.),
    };
    let r = grid.study(pose, 10., &c).unwrap();
    check(r.stats.fill, 30e6 / 4. * 100. / 3. * 8.);
    let delta = grid.solid(pose, &c).unwrap().volume();
    grid.proposed = false;
    let before = grid.solid(pose, &c).unwrap().volume();
    check(delta - before, r.stats.fill - r.stats.cut);
    let baseline = grid.study(pose, 100., &c).unwrap();
    check(baseline.stats.area, 240e6);
    assert!(baseline.contours.is_empty());
}
#[test]
fn bad_grid_and_contour_rejections() {
    let p = Placement::default();
    let flag = AtomicBool::new(false);
    let mut grid = ramp(3, 4);
    assert!(grid.study(p, 0., &flag).is_err());
    assert!(grid.study(p, 0.01, &flag).is_err());
    assert!(grid.solid(p, &AtomicBool::new(true)).is_err());
    grid.elevations[3].x = f64::NAN;
    assert!(grid.solid(p, &flag).is_err());
    grid.elevations.remove(3);
    assert!(grid.study(p, 250., &flag).is_err());
    grid.columns = 1;
    assert!(grid.solid(p, &flag).is_err());
    let invalid = Grid {
        size: V3::new(200., 200., 0.),
        ..ramp(2, 2)
    };
    assert!(invalid.solid(p, &flag).is_err());
}

#[test]
fn generated_survey_deltas_equal_closed_solid_volume_changes() {
    let mut state = 0x73f3_f396_7ea8_6f9d_u64;
    let mut next = || {
        state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
        ((state >> 32) % 2001) as f64 - 1000.
    };
    let c = AtomicBool::new(false);
    for i in 0..128 {
        let mut grid = ramp(2 + i % 7, 2 + i % 9);
        let pose = Placement {
            origin: V3::new(next() * 10., next() * 2., next()),
            angle: next() / 180.,
            scale: 0.25 + (i % 10) as f64,
        };
        for h in &mut grid.elevations {
            *h = V2::new(next(), next())
        }
        let study = grid.study(pose, 250., &c).unwrap();
        let after = grid.solid(pose, &c).unwrap();
        grid.proposed = false;
        let before = grid.solid(pose, &c).unwrap();
        let residual = (after.volume() - before.volume()) - (study.stats.fill - study.stats.cut);
        assert!(residual.abs() < 1e-10 * (after.volume() + before.volume()));
        assert!(study.stats.fill >= 0. && study.stats.cut >= 0.);
        for contour in study.contours {
            assert!((contour.elevation % 250.).abs() < 1e-8 && contour.a != contour.b);
        }
    }
}
