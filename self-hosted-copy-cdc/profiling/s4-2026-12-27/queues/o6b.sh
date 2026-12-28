# o6b.sh: on the Bench Host, build O6b (hand-off depth 2, 027358c4, plus 48673c79: a rejected hand-off waits for
# the earlier batch, a hand-off to a closed or fenced writer waits for the batch in flight and throws its failure,
# the guard check records no fence; on O3 9a0e9e78) and run it once, quiet-aligned,
# with the 1 s heartbeat and store and target probed, against fq31 (O3 + 1 s heartbeat, quiet-aligned).
S=~/s4/shc/profiling/s4-2026-12-27
sh $S/build-full.sh 48673c7921a71d4e3ffffc28acb18c4279b1b0b7 >> ~/s4/xr-build.out 2>&1 || exit 1
TAPSTATE_JAVA_OPTS=-Dtapstate.hz.heartbeat-interval=1s PROBE_TARGET=1 sh $S/run.sh b_medium_o6b1 48673c79
