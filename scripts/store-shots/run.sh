#!/bin/zsh
# Store screenshots, on the Mac with a booted simulator (see README.md next to this file).
#   scripts/store-shots/run.sh <sim-udid> <name>    -> raw shots in $WORK/raw/<name>
# Needs the nv CLI: (cd core && cargo build --release --bin nv)
set -u
U=$1; NAME=$2
HERE=${0:A:h}; REPO=${HERE:h:h}; WORK=${WORK:-/tmp/nvshots}
export PATH=$HOME/fvm/default/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
curl -s -m 5 -X POST http://127.0.0.1:8765/quit >/dev/null 2>&1; sleep 1; pkill -f "python3 .*orch.py"
mkdir -p $WORK && rm -rf $WORK/raw/$NAME
nohup python3 $HERE/orch.py $U $REPO/core/target/release/nv $WORK/raw/$NAME > $WORK/orch-$NAME.log 2>&1 &
sleep 3
cd $REPO/app
flutter test integration_test/appstore_shots_test.dart -d $U > $WORK/test-$NAME.log 2>&1
echo EXIT=$? >> $WORK/test-$NAME.log
tail -1 $WORK/test-$NAME.log
