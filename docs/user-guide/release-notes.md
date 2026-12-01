# Release Notes: Loss Prevention

## Version 2026.3.0

**Fixed**:

- Fixed pipelines starting before video streams were ready, by checking stream readiness at startup.
- Fixed camera selection in person re-identification so it uses the camera that matches the target workload.
- Fixed unreliable model and sample-video downloads by adding retries, fallbacks, and file validation.

**Improved**:

- Improved stream-density measurement accuracy by weighting FPS samples by their duration.
- Improved benchmark reliability by isolating each run's results and consolidating the correct run.
- Improved GPU work distribution in stream-density runs with a configurable number of model instances.

## Version 2026.2.0

**New**:

- Added configurable `INFERENCE_INTERVAL` option for the detection stage.
- Added per-camera target FPS key in the camera configuration.

**Improved**:

- Improved pipeline performance.
- Updated the benchmark warmup duration.
- Migrated model handling from Optimum to OpenVINO™ Model Server (OVMS).
- Updated the Performance Tools submodule.

**Fixed**:

- Fixed the ASC detection and classification GPU render pipeline.
- Fixed the age verification workload failure.
- Fixed a gvapython issue.
- Fixed a self-referencing variable definition in the Makefile.
- Updated pip, Pillow, and Deep Learning Streamer (DL Streamer) image tags to resolve dependency issues.
- Resolved 20 patchable Trivy CVEs across the Docker images.

For more details, refer to
[What's Changed](https://github.com/intel-retail/loss-prevention/releases/tag/v2026.2.0).
