# shared/physics

- `sim_world.gd` (`SimWorld`): one PhysicsServer3D space in MANUAL stepping mode, with its bodies in creation order. It provides stepping (`space_step_safe`, `space_step_batch`), snapshots (`space_save_state` / `space_restore_state`), exact transfer between identically built worlds (`copy_state_from`), partial `space_clone_state`, observable-state capture and hashing, safe cleanup and live-RID accounting. Every engine call is written out in full so it can be copied.
- `scenarios.gd` (`Scenarios`): example world recipes (`ground`, `box_stack`, `rain`). A recipe always builds the same bodies in the same order, which exact transfer requires.
