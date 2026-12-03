# shared/visualization

- `world_view.gd` (`WorldView`): draws a `SimWorld`'s bodies (solid, ghost overlay or offset). It only reads transforms from the physics server.
- `trail.gd` (`Trail`): lines, markers and box outlines (trajectories, hitboxes).
- `line_graph.gd` (`LineGraph`): a dependency-free multi-series chart.
- `scene_kit.gd`, `orbit_camera.gd`, `palette.gd`: the shared stage, camera and colour language (authoritative = amber, predicted = cyan, corrected = green, divergence = red).
