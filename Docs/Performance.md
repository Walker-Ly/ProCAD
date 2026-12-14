# Hardware measurements

Measured December 13, 2026, on the available eight-core Apple M1, 16 GiB of unified memory, macOS 27.2.1, Xcode 27.2 and Rust 1.100.1. The requested 60 fps is an engineering target. These local observations vary with load, power state, resolution, shader caching, camera path and model.

## What the user sees

The native AppKit integration harness records actual Metal drawable presentation timestamps in a separate process. It uses the debug kernel and the same MTKView, SwiftUI components and commands as the editor. A short run is useful for spotting regressions. It does not establish the experience for every camera position or a full working day.

| Interaction | Output | Presented frames | Observed rate |
| --- | --- | ---: | ---: |
| Skyline opening | Long edge capped at 2,130 px | 430 in 7.30 s | 58.77 fps |
| Orbit in the 320-body kitchen | 1,796 × 1,426 | 239 | 58.77 fps |
| Walk in the imported plan | 2,162 × 1,616 | 95 | 59.37 fps |
| Walk in the kitchen | 2,162 × 1,616 | 93 | 59.35 fps |

The orbit test drives input at 120 Hz. The 95th percentile inter-presentation time was 16.67 ms. Other trials recorded 56.77–60 fps for the kitchen walk. The timing of the first presented model frame depends on window occlusion. The scripted complete intro, replay and hide/restore sequence recorded its first visible model frame after 9.02 seconds. Earlier tests without the visibility exercise recorded 0.58–1.60 seconds to present the model behind the introduction. These tests exclude OS process launch. Skyline is a separately timed introduction with immediate skip controls. Its duration is independent of document load time.

The early-skip test opens the 320-body kitchen example in a warm AppKit process. This measures a document launch. A direct app launch now shows the project chooser. It observed scene and device readiness after 401 ms and sent Escape after the first animation presentation at 869 ms. At 1,059 ms the overlay was gone, Metal had presented a model frame and a hit test at the center reached the model viewport. That run measured 58.75 fps for Skyline, 59.36 fps in the imported plan and 58.72 fps walking in the kitchen. These are single-machine measurements. A fresh launch can incur additional startup costs.

## Live blueprint measurements

On the M1 test machine, the first room drag in a blank blueprint took 66.6 ms from mouse-down until the native Metal view took the five-body preview for rendering. Other trials recorded 65.6–75.3 ms. The test covers creation of four walls and a fitted floor at once. It does not measure display scanout latency, sustained drag rate or edits in a large assembly. The preview queue keeps one running candidate and one pending replacement.

## ProVision and Radiance

The Release offscreen test uses 12 copies of the bearing fixture, 168 visible bodies, 234,240 fine or 45,888 interactive triangles, four-sample MSAA, a rotating camera and shadows. It warms eight frames and samples 120 per setting. CPU time covers encoding and submission, GPU time comes from Metal timestamps, and the serialized mean includes a wait for completion. Offscreen times should not be converted into claims about screen refresh rate.

| Pixels | Detail | CPU p50 | GPU p50 | GPU p95 | Serialized mean | Metal allocations |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 1,440 × 900 | Interactive | 0.192 ms | 1.070 ms | 3.833 ms | 2.087 ms | 90.7 MiB |
| 1,440 × 900 | Fine | 0.466 ms | 6.688 ms | 8.574 ms | 7.863 ms | 105.3 MiB |
| 1,920 × 1,080 | Interactive | 0.244 ms | 1.528 ms | 4.414 ms | 2.812 ms | 119.6 MiB |
| 1,920 × 1,080 | Fine | 0.491 ms | 9.119 ms | 11.077 ms | 10.253 ms | 134.8 MiB |

Device, textures and pipelines took 201.06 ms to initialize. The 168-body geometry build took 3.7 ms. Live movement uses coarser curved derivatives where available and defers the contact pass. ProVision stops requesting frames without activity after finishing any optional refinement.

The 280-feature Juniper House route was sampled at 180 camera positions at 1,920 × 1,080. Median CPU submission was 0.554 ms. Median GPU time was 6.350 ms with 12.630 ms at p95. Serialized mean was 8.225 ms. The preview movie uses additional contact shading, view captions and video encoding. Export and verification of two matched routes took 17.47 seconds for 50.33 seconds of silent 1,600 × 900 H.264 video at 30 fps.

The 24-sample, 1,024 × 640 Juniper photograph took 8.07 seconds including accelerator preparation. A higher-quality 96-sample run at 1,600 × 1,000 took 43–79 seconds per Juniper view. The simpler imported plan took 14–16 seconds per view. These are progressive still captures. The interactive renderer remains the movement path, and changing the view cancels the outstanding request.

In a 3,200 × 2,000 cancellation experiment the GPU reported 219.2 MiB allocated before capture, 551.2 MiB during the export and 181.7 MiB afterward. Cancellation completed in 49.9 ms in this Release run. The separate 1,600 × 1,000 integration test observed 120.5 ms during concurrent compilation. Large-film cleanup runs after completion, error and cancellation. GPU work in flight can still finish before cancellation takes effect.

## Kernel, drawings and documents

The Release tools include construction, topology checks and display derivatives. The table was captured during a concurrent Xcode build. The first three rows use four Rust workers. The 4,096-wall case also crosses Swift and C. Incremental tests change one placement and retain the prior immutable scene.

| Model | Full regeneration | Single edit p50 | Single edit p95 | Retained geometry arrays |
| --- | ---: | ---: | ---: | ---: |
| 256 mixed pieces | 3.131 ms | 0.070 ms | 0.142 ms | 10.96 MiB |
| 1,000 blocks | 3.446 ms | 0.259 ms | 0.342 ms | 3.59 MiB |
| 5,000 blocks | 13.912 ms | 2.373 ms | 4.290 ms | 17.97 MiB |
| 4,096 walls from Swift | 17.799 ms | 3.156 ms | 5.867 ms | 14.72 MiB |

- Mixed parts alternate among bored cylinders, rounded prisms, rectangular shells and chamfered prisms. Full regeneration uses 40 samples per worker count up to 1,000 pieces and 15 for 5,000 blocks. Incremental runs use 80 samples per pure Rust workload. The Swift case uses one initial build and 125 edits.
- Small operations remain serial. Worker counts have variable benefits. The single-, two- and four-worker medians for 5,000 blocks were 30.876, 17.127 and 13.912 ms during a run that overlapped Xcode validation. An earlier four-worker run took 11.861 ms. A dependency level shares its bounded worker group.
- A fixed ray through the mixed-part BVH took 0.0090 ms median in 1,000 trials. The cost depends on how many bounds and triangles the ray meets.
- Ten 4,096-wall serialization trials took 113.765 ms median to encode and 81.420 ms to decode. AppKit captures the immutable snapshot before unblocking user interaction. Recovery writes have a serial utility queue. The assembly stress test completed 5,000 edits and 20 checkpoint round trips in 160.144 ms. Multi-day stability remains unverified.
- The 11-sheet house PDF took 259.39 ms median across eight exports. The full finish comparison plus all 44 candidate cladding forecasts took 1.46 ms median across 100 trials. The 19.18 m, three-stop route was planned in 2.65 ms. A 35-station Contour study averaged 0.007 ms over 200 repetitions.
- Tally measured a concave polygon with 256 corners in 0.277 ms median and 0.613 ms p95. The same 256 coordinates took 0.0009 ms as a run and 0.0149 ms as distinct count locations. These are kernel-only measurements over 80 repeats on alternating 8 and 10 m radii while Xcode was compiling. They exclude UI, undo and drawing publication.
- The 2,048-square plan scan ran in 6.401 ms median on the scalar path and 1.325 ms using NEON over 40 samples. NEON skips uniform grayscale spans whose vertical occupancy stays unchanged. Random-width equivalence tests cover incomplete tails. A separate hand-written NEON section transformation showed no consistent benefit and was removed.
- The Rust and Swift load processes reported 82,083,840 and 75,513,856 bytes peak resident set, respectively. The Metal benchmark had a 494,371,608-byte peak memory footprint. These are separate processes and metrics. They should not be summed.

After Xcode finished, a separate repeat measured 17.162, 14.358 and 11.514 ms median for 5,000 blocks with one, two and four workers respectively. A 4,096-wall build across Swift and Rust took 10.662 ms with single edits at 2.529 ms median and 3.567 ms p95. The 11-sheet PDF took 228.61 ms median. The repeated plan scan measured 4.538 ms scalar and 0.910 ms NEON. Tally measured the 256-corner area in 0.259 ms median and 0.286 ms p95. These differences illustrate why both concurrent and isolated timings are relevant.

Run `Scripts/bench.sh` for the release cases and `Scripts/check.sh` for live presentation timings and correctness. See the [validation record](Validation.md) for the independent readers, mutation driver and fixture coverage.

