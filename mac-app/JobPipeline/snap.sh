#!/bin/zsh
# Debug: ./snap.sh <light|dark> [steps] -> writes PNGs to docs/screenshots/
HERE="${0:A:h}"
OUT="$HERE/../../docs/screenshots"
SCRATCH="${TMPDIR:-/tmp}/jobpipeline-fixture"
rm -rf "$SCRATCH"; mkdir -p "$SCRATCH"; cp "$HERE/Fixtures/sample.db" "$SCRATCH/jobs.db"; cp -R "$HERE/Fixtures/root" "$SCRATCH/root"
APP=$(xcodebuild -scheme JobPipeline -configuration Debug -showBuildSettings 2>/dev/null | awk '/ BUILT_PRODUCTS_DIR/{print $3}')/JobPipeline.app
pkill -x JobPipeline 2>/dev/null; sleep 0.5
STEPS=(); [ -n "$2" ] && STEPS=(JOBPIPELINE_SNAPSHOT_STEPS="$2")
env JOBPIPELINE_DB="$SCRATCH/jobs.db" JOBPIPELINE_ROOT="$SCRATCH/root" JOBPIPELINE_APPEARANCE="${1:-light}" JOBPIPELINE_SNAPSHOT_DIR="$OUT" JOBPIPELINE_SNAPSHOT_TAG="${1:-light}" JOBPIPELINE_SNAPSHOT_QUIT=1 $STEPS "$APP/Contents/MacOS/JobPipeline"
