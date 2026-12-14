# Skyline

[Watch the rendered shot](../Examples/ProCAD%20Launch.mp4). The movie is a sample. The app creates each frame in Metal during launch, without bundling or decoding a video.

A normal app launch starts one flight in the welcome window. When opening a file directly, the first document hosts the flight instead. The welcome screen does not create an untitled project. Additional document windows don't repeat the flight. Reopening from the Dock after closing every document can start a new flight. Click the picture, press Space or Escape, or use Skip to go to the workspace immediately. Click the skyline P at the upper left of the workspace or choose Help → Replay Skyline to run it again. Help → Play Skyline at Launch controls the next launch. The system Reduce Motion setting suppresses the animation. The welcome window offers recovery when saved checkpoints are available. Choose **Window → Welcome to ProCAD** to bring the chooser back without replaying the flight.

Playback starts when the window is visible. It pauses if the window is hidden, minimized or reported fully covered by macOS. Restoring the window resumes from its last visible frame. Activating an already open document through the Dock leaves its editing session in place. Use the P to replay the sequence on demand.

The 7.4-second sequence has independent timing. Its duration doesn't estimate the remaining load time. The last frame waits for any remaining model evaluation. The shader and two image layers are loaded off the main actor. Offscreen export can wait for a GPU command to finish, while interactive playback presents through a bounded Metal command queue.

- [Skyline.swift](../ProCAD/Launch/Skyline.swift) makes a repeatable city layout, positions the camera on a banking curve, and draws a transparent elevation and dimension plate using Core Graphics and Core Text.
- [Skyline.metal.txt](../ProCAD/Launch/Skyline.metal.txt) builds chamfered facades, crowns, towers, lights and skybridges by instancing, adds a moving construction wave, and exposes the skyline through a directional glow pass. The last shot unspools a sheet with a spiral edge and a print fixed to its surface. The photographic logo comes from the [original supplied PNG](AppIcon.md).
- [Opening.swift](../ProCAD/Launch/Opening.swift) limits the longer drawable edge to 2,130 pixels and stops producing frames on completion, dismissal or removal. City geometry never enters the model.
- [LaunchTests.swift](../Tests/LaunchTests.swift) samples the camera trajectory and tests for collisions, checks distinct rendered keyframes, and can render a 1600 × 1000 H.264 preview at 60 fps. Run `Scripts/preview-launch.sh` to create and decode-check `.build/Skyline.mp4`.

