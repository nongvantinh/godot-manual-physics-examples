# shared/networking

- `lossy_channel.gd` (`LossyChannel`): a seeded one-way link in simulated time, with latency, jitter, loss, reordering and duplication. The same seed always gives the same delivery schedule, so adverse network conditions are reproducible in tests. Used by demos 01 and 02.
