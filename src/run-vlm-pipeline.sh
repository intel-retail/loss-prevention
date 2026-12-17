#!/bin/bash

# Entry point for vlm-pipeline-runner; the LP flow lives in run-pipeline.sh.

set -euo pipefail

if [ "${VLM_WORKLOAD_ENABLED:-0}" != "1" ]; then
    echo "VLM_WORKLOAD_ENABLED=${VLM_WORKLOAD_ENABLED:-unset}: no lp_vlm workload in the camera config, exiting."
    exit 0
fi

echo "########### lp_vlm workload is detected in camera-workload config #############"
bash /home/pipeline-server/lp-vlm/gvapython/vlm_od_pipeline.sh
echo "############# lp_vlm WORKLOAD COMPLETED SUCCESSFULLY #############"
sleep 10m
