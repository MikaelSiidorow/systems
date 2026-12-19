**Keep heavy jobs off Hestia.** Hestia also serves T3, Home Assistant and the databases. Run simulations, parallel test workers, headless browsers, game exports and large builds on Phobos (the `phobos WSL` linked environment) or in CI. If Phobos is unavailable, run one worker at a time.

**On Phobos**, wrap each heavy batch once with `heavy -- <command> …`, outside project locks. Wait for the slot or use CI. Never retry a busy job unwrapped. Keep lightweight checks and persistent servers outside the queue. Use `heavy status` to see the current job.
