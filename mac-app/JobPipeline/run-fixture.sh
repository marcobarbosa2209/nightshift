#!/bin/zsh
# Launch the Debug build against a scratch copy of the fixture DB. Usage: ./run-fixture.sh [screen] [appearance]
HERE="${0:A:h}"
SCRATCH="${TMPDIR:-/tmp}/jobpipeline-fixture"
rm -rf "$SCRATCH"; mkdir -p "$SCRATCH"
cp "$HERE/Fixtures/sample.db" "$SCRATCH/jobs.db"
cp -R "$HERE/Fixtures/root" "$SCRATCH/root"
APP=$(xcodebuild -scheme JobPipeline -configuration Debug -showBuildSettings 2>/dev/null | awk '/ BUILT_PRODUCTS_DIR/{print $3}')/JobPipeline.app
pkill -x JobPipeline 2>/dev/null; sleep 0.5
JOBPIPELINE_DB="$SCRATCH/jobs.db" JOBPIPELINE_ROOT="$SCRATCH/root" JOBPIPELINE_APPEARANCE="${2:-system}" "$APP/Contents/MacOS/JobPipeline" -screen "${1:-today}" &
