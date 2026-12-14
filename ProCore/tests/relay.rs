use procore::{datum::*, forge::Boolean, relay::*, spatial::*};
use std::sync::{Arc, atomic::AtomicBool};
fn block(id: u64, x: f64) -> Node {
    Node {
        id,
        pose: Placement {
            origin: V3::X * x,
            ..Placement::default()
        },
        recipe: Recipe::Block(V3::new(4., 4., 4.)),
    }
}
fn combine(id: u64, left: u64, right: u64) -> Node {
    Node {
        id,
        pose: Placement::default(),
        recipe: Recipe::Combine {
            left,
            right,
            operation: Boolean::Union,
        },
    }
}
fn build(nodes: Vec<Node>, prev: Option<&Scene>) -> Scene {
    Scene::evaluate(nodes, prev, &AtomicBool::new(false), 4).unwrap()
}
#[test]
fn invalidation_and_reordering() {
    let mut nodes = vec![
        block(1, 0.),
        block(2, 3.),
        block(3, 10.),
        combine(4, 1, 2),
        combine(5, 3, 4),
    ];
    let a = build(nodes.clone(), None);
    assert_eq!(a.rebuilt, 5);
    nodes.swap(0, 2);
    let b = build(nodes.clone(), Some(&a));
    assert_eq!(b.rebuilt, 0);
    nodes[2].pose.origin = V3::X;
    let c = build(nodes.clone(), Some(&b));
    assert_eq!(c.rebuilt, 3);
    assert!(Arc::ptr_eq(&c.bodies[0], &b.bodies[0]));
    assert_eq!(c.bodies[4].solid.volume(), 160.);
    assert_eq!(b.bodies[4].solid.volume(), 176.);
    for n in [
        vec![block(1, 0.), block(1, 1.)],
        vec![combine(1, 1, 2)],
        vec![block(1, 0.), combine(2, 1, 3)],
    ] {
        assert!(Scene::evaluate(n, None, &AtomicBool::new(false), 4).is_err());
    }
    assert!(Scene::evaluate(nodes, Some(&a), &AtomicBool::new(true), 4).is_err());
}
#[test]
fn concurrent_transactions_and_spatial_queries() {
    let nodes: Vec<_> = (0..512u64).map(|i| block(i + 1, 8. * i as f64)).collect();
    let a = build(nodes, None);
    std::thread::scope(|s| {
        for i in 0..4 {
            let scene = &a;
            s.spawn(move || {
                let mut n = scene.nodes.clone();
                n[i].pose.origin.z = 1.;
                let b = build(n, Some(scene));
                assert_eq!(b.rebuilt, 1);
            });
        }
    });
    let ray = Ray {
        origin: V3::new(8. * 300., 0., 20.),
        direction: -V3::Z,
        radius: 0.05,
        max_z: f64::INFINITY,
    };
    let mut mask = vec![1; 512];
    let h = a.pick(ray, &mask, Filter::Face).unwrap();
    assert_eq!((h.body, h.position.z), (300, 4.));
    let side = Ray {
        origin: ray.origin + V3::new(2., 1., 0.),
        ..ray
    };
    let e = a.pick(side, &mask, Filter::Edge).unwrap();
    assert_eq!(e.position.z, 4.);
    assert!(a.pick(side, &mask, Filter::Vertex).is_none());
    assert_eq!(
        a.pick(
            Ray {
                origin: side.origin + V3::Y,
                ..side
            },
            &mask,
            Filter::Vertex
        )
        .unwrap()
        .body,
        300
    );
    assert_eq!(
        a.pick(Ray { max_z: 2., ..ray }, &mask, Filter::Body)
            .unwrap()
            .position
            .z,
        0.
    );
    mask[300] = 0;
    assert!(a.pick(ray, &mask, Filter::Face).is_none());
}

#[test]
fn transform_tracks_upstream_changes() {
    let mut nodes = vec![
        block(1, 0.),
        block(2, 2.),
        Node {
            id: 3,
            pose: Placement {
                angle: 0.3,
                ..Placement::default()
            },
            recipe: Recipe::Transform {
                source: 1,
                axis: V3::new(1., 2., 1.),
            },
        },
        combine(4, 2, 3),
    ];
    let a = build(nodes.clone(), None);
    nodes[0].pose.origin = V3::X;
    let b = build(nodes.clone(), Some(&a));
    assert_eq!(b.rebuilt, 3);
    assert!(Arc::ptr_eq(&a.bodies[1], &b.bodies[1]));
    assert_ne!(a.bodies[3].solid.volume(), b.bodies[3].solid.volume());
    nodes[2].pose.scale = 2.;
    assert_eq!(
        Scene::evaluate(nodes.clone(), Some(&b), &AtomicBool::new(false), 2)
            .unwrap_err()
            .node,
        Some(2)
    );
    nodes.swap(0, 2);
    assert_eq!(
        Scene::evaluate(nodes, Some(&b), &AtomicBool::new(false), 2)
            .unwrap_err()
            .node,
        Some(0)
    );
}

#[test]
fn closed_freeform_seam_in_feature_history() {
    use procore::spline::{Axis, Surface};
    let sheet = |id, depth: f64| {
        let q = [0.25, -0.25, 0.25];
        let p: Vec<_> = (0..9)
            .map(|k| {
                let (i, j) = (k % 3, k / 3);
                V3::new(
                    i as f64 / 2.,
                    j as f64 / 2.,
                    1. + depth * (0.1 - q[i] - q[j]),
                )
            })
            .collect();
        Node {
            id,
            pose: Placement::default(),
            recipe: Recipe::Nurbs {
                roof: Surface::new(
                    Axis::bezier(3).unwrap(),
                    Axis::bezier(3).unwrap(),
                    &p,
                    &[1.; 9],
                )
                .unwrap(),
                base: 0.,
            },
        }
    };
    let model = build(vec![sheet(1, 0.08), sheet(2, 0.), combine(3, 1, 2)], None);
    let result = &model.bodies[2];
    assert!((result.solid.volume() - 1. - 0.0004 * std::f64::consts::PI).abs() < 1e-8);
    assert!(!result.mesh.indices.is_empty() && result.draft.is_some());
    let again = build(model.nodes.clone(), Some(&model));
    assert_eq!(again.rebuilt, 0);
    assert!(Arc::ptr_eq(result, &again.bodies[2]));
}
