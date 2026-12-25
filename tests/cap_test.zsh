#!/bin/zsh
# Tests the in-flight cap gate in scripts/offload with a stub gh (no network).
# Run: zsh tests/cap_test.zsh   (exit 0 = all pass)
set -u
# An exported setting would make the default checks test the variable, not the default.
unset OFFLOAD_MAX OFFLOAD_BURST OFFLOAD_IDLE_TTL OFFLOAD_BURST_MAXMIN OFFLOAD_CAP_WAIT OFFLOAD_CAP_POLL
here=${0:A:h}; helper=$here/../scripts/offload
fails=0
check() { if eval "$2"; then print "ok   $1"; else print "FAIL $1"; fails=$((fails+1)); fi }

setup() {
  T=$(mktemp -d); mkdir -p $T/bin $T/home
  print 0 > $T/count; print 0 > $T/queued; : > $T/dispatched
  cat > $T/bin/gh <<STUB
#!/bin/zsh
T=$T
case "\$*" in
  *"api users/"*repos*) print x >> \$T/repocalls; [[ -f \$T/repofail ]] && exit 1; [[ -f \$T/repoempty ]] && exit 0; print o/a; print o/b ;;
  api*) print 0123456789abcdef0123456789abcdef01234567 ;;
  *"run list"*"-R o/b"*"-s queued"*) print x >> \$T/queuedcalls; [[ -f \$T/queuedfail ]] && exit 1; [[ -f \$T/queued_b ]] && cat \$T/queued_b || cat \$T/queued ;;
  *"run list"*"-s queued"*) print x >> \$T/queuedcalls; cat \$T/queued ;;
  *"run list"*"--json status"*) print x >> \$T/countcalls; [[ -f \$T/countfail ]] && exit 1; [[ -f \$T/countempty ]] && exit 0; cat \$T/count ;;
  *"run view"*) print x >> \$T/viewcalls; print "in_progress null" ;;
  # Like GitHub, a dispatched run only shows up in the in-flight count once it is listed.
  *"workflow run"*) print x >> \$T/dispatched; print x >> \$T/pending ;;
  *"run list"*displayTitle*) if [[ -s \$T/pending ]]; then k=\$(wc -l < \$T/pending); : > \$T/pending; print \$(( \$(cat \$T/count) + k )) > \$T/count; fi; print 4242 ;;
  *) exit 0 ;;
esac
STUB
  chmod +x $T/bin/gh
}
# -t 15: short enough to burst (OFFLOAD_BURST_MAXMIN, default 20); TMO overrides it.
run() { HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_POLL=1 zsh $helper -n -t ${TMO:-15} o/r main true >/dev/null 2>$T/err; }
lockf() { print $T/home/Projects/.offload/.dispatch.flock; }
# 0 if nobody holds the dispatch flock
lockfree() { zsh -c 'zmodload zsh/system; zsystem flock -t 0 -f fd "$1"' _ "$(lockf)" 2>/dev/null; }
# hold the flock in another process for $1 seconds; prints its pid
holdlock() { mkdir -p ${$(lockf):h}; : >> $(lockf); zsh -c 'zmodload zsh/system; zsystem flock -f fd "$1" || exit 9; sleep "$2"' _ "$(lockf)" "$1" >/dev/null 2>&1 & print $!; sleep 0.5; }

setup; print 2 > $T/count
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "below the cap dispatches" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'
check "lock released after dispatch" 'lockfree'

setup; print 5 > $T/count; print 3 > $T/queued
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "below the base cap of 6 dispatches without asking about CI" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 && ! -e $T/queuedcalls && ! -e $T/repocalls ]]'

setup; print 6 > $T/count; print 1 > $T/queued
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "at the base cap with a CI run queued exits 75" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'
check "busy message names the burst rule" 'grep -q "burst to 10 only while no CI run is queued" $T/err'

setup; print 6 > $T/count
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "at the base cap with no CI queued bursts" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

setup; print 9 > $T/count
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "default burst: 9 in flight still dispatches while CI is idle" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

setup; print 6 > $T/count; : > $T/repofail
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "the CI check fails closed" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'

setup; print 6 > $T/count
OFFLOAD_CAP_WAIT=0 run; print 6 > $T/count; OFFLOAD_CAP_WAIT=0 run; rc=$?
check "the CI check is cached between dispatchers" '(( rc == 0 )) && [[ $(wc -l < $T/repocalls) -eq 1 && $(wc -l < $T/dispatched) -eq 2 ]]'

setup; print 6 > $T/count
OFFLOAD_IDLE_TTL=0 OFFLOAD_CAP_WAIT=0 run; print 6 > $T/count; OFFLOAD_IDLE_TTL=0 OFFLOAD_CAP_WAIT=0 run; rc=$?
check "an expired cache asks again" '[[ $(wc -l < $T/repocalls) -eq 2 ]]'

setup; print 6 > $T/count; print 1 > $T/queued_b
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a queued run in the second repo blocks the burst" '(( rc == 75 )) && [[ ! -s $T/dispatched && $(wc -l < $T/queuedcalls) -eq 2 ]]'

setup; print 6 > $T/count; : > $T/queuedfail
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a failed queued-runs read counts as busy" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'

setup; print 6 > $T/count; : > $T/repoempty
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "an empty repo list counts as busy" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'

setup; print 6 > $T/count; print 1 > $T/queued
OFFLOAD_CAP_WAIT=0 run; print 0 > $T/queued; OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a cached busy verdict holds for the next dispatcher" '(( rc == 75 )) && [[ ! -s $T/dispatched && $(wc -l < $T/repocalls) -eq 1 ]]'

setup; print 6 > $T/count
TMO=60 OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a run longer than OFFLOAD_BURST_MAXMIN never bursts" '(( rc == 75 )) && [[ ! -s $T/dispatched && ! -e $T/repocalls ]]'

setup; print 6 > $T/count
TMO=21 OFFLOAD_CAP_WAIT=0 run; rc=$?
check "the default burst length is 20: -t 21 never bursts" '(( rc == 75 )) && [[ ! -s $T/dispatched && ! -e $T/repocalls ]]'

setup; print 6 > $T/count
OFFLOAD_BURST_MAXMIN=60 TMO=60 OFFLOAD_CAP_WAIT=0 run; rc=$?
check "OFFLOAD_BURST_MAXMIN is read: 60 lets -t 60 burst" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

setup
TMO=abc OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a non-number -t is refused" '(( rc == 2 )) && [[ ! -s $T/dispatched ]]'

setup; print 6 > $T/count
TMO=20 OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a run of exactly OFFLOAD_BURST_MAXMIN may burst" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

setup; print 3 > $T/count
OFFLOAD_MAX=3 OFFLOAD_BURST=5 OFFLOAD_CAP_WAIT=0 run; rc=$?
check "OFFLOAD_BURST above OFFLOAD_MAX bursts while idle" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

setup; print 10 > $T/count
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "at the cap exits 75" '(( rc == 75 ))'
check "at the cap does not dispatch" '[[ ! -s $T/dispatched ]]'
check "lock released after refusal" 'lockfree'

setup; print 3 > $T/count
OFFLOAD_MAX=3 OFFLOAD_CAP_WAIT=0 run; rc=$?
check "OFFLOAD_MAX is honoured" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'

setup; touch $T/countfail
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "unreadable count never dispatches" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'

setup; holder=$(holdlock 30)
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a lock held by a live process blocks" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'
check "a live holder keeps its lock" '! lockfree'
kill -KILL $holder 2>/dev/null; wait $holder 2>/dev/null
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a killed holder leaves nothing stale: next dispatch proceeds" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

setup; holder=$(holdlock 3)
OFFLOAD_CAP_WAIT=1 run; rc=$?
check "waits for a live holder, then dispatches" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'
wait $holder 2>/dev/null

setup; touch $T/countempty
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a count that prints nothing never dispatches" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'

# While waiting at the cap, the lock is free for others (it is held only around a count).
setup; print 10 > $T/count
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=1 OFFLOAD_CAP_POLL=3 zsh $helper -n o/r main true >/dev/null 2>&1 & p=$!
sleep 1.5
lockfree; free=$?
kill -TERM $p 2>/dev/null; wait $p 2>/dev/null
check "the lock is not held while waiting at the cap" '(( free == 0 ))'

# Without -n, the lock is released once the run is listed, before the long wait for its result.
setup; print 2 > $T/count
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=0 OFFLOAD_POLL=30 zsh $helper o/r main true >/dev/null 2>&1 & p=$!
sleep 8
lockfree; free=$?
kill -TERM $p 2>/dev/null; wait $p 2>/dev/null
check "without -n the lock is released while waiting for the result" '(( free == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

# Default pacing (no OFFLOAD_CAP_POLL): a failed count is retried once a minute, not every 2 s.
setup; touch $T/countfail
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=1 zsh $helper -n o/r main true >/dev/null 2>&1 & p=$!
sleep 8
kill -TERM $p 2>/dev/null; wait $p 2>/dev/null
check "a failed count is not retried every 2 s (default pacing)" '[[ $(wc -l < $T/countcalls) -le 1 && ! -s $T/dispatched ]]'

# Default pacing: a busy lock is retried every 2 s, so the waiter goes soon after the holder.
setup; holder=$(holdlock 3)
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=1 zsh $helper -n o/r main true >/dev/null 2>&1 & p=$!
sleep 12
dispatched=$(wc -l < $T/dispatched); kill -TERM $p 2>/dev/null; wait $p 2>/dev/null
check "default pacing retries a busy lock within seconds" '(( dispatched == 1 ))'

# A TERM to offload alone during a default 60 s wait at the cap is acted on at once.
setup; print 10 > $T/count
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=1 perl -e '$SIG{INT}=$SIG{TERM}=$SIG{HUP}="DEFAULT"; exec @ARGV' zsh $helper -n o/r main true >/dev/null 2>&1 & p=$!
sleep 2; kill -TERM $p; sleep 2
kill -0 $p 2>/dev/null && { kill -KILL $p 2>/dev/null; alive=1; } || alive=0
wait $p 2>/dev/null
check "TERM to offload alone during a 60 s wait ends it within 2 s" '(( alive == 0 )) && [[ ! -s $T/dispatched ]]'

# An unusable lock path exits 70 at once, without dispatching.
setup; mkdir -p $T/home/Projects; : > $T/home/Projects/.offload
t0=$SECONDS; OFFLOAD_CAP_WAIT=1 run; rc=$?; dt=$(( SECONDS - t0 ))
check "an unusable lock path exits 70 at once" '(( rc == 70 && dt <= 3 )) && [[ ! -s $T/dispatched ]]'

# A dispatcher that never got the lock says so when it gives up.
setup; holder=$(holdlock 30)
OFFLOAD_CAP_WAIT=0 run; rc=$?
kill -KILL $holder 2>/dev/null
check "never getting the lock gives its own message" '(( rc == 75 )) && grep -q "dispatch lock stayed held by another offload" $T/err'

# Without -n, a TERM to offload alone during the result wait (OFFLOAD_POLL 120 s) is acted on at once.
setup; print 2 > $T/count
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=0 OFFLOAD_POLL=120 perl -e '$SIG{INT}=$SIG{TERM}=$SIG{HUP}="DEFAULT"; exec @ARGV' zsh $helper o/r main true >/dev/null 2>&1 & p=$!
sleep 8; kill -TERM $p; sleep 2
kill -0 $p 2>/dev/null && { kill -KILL $p 2>/dev/null; alive=1; } || alive=0
wait $p 2>/dev/null
check "TERM to offload alone during the result wait ends it within 2 s" '(( alive == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

# The sleeper is killed with offload, so a caller reading its stdout through a pipe gets EOF at once.
setup; print 10 > $T/count
{ sh -c 'echo $$ > "$1"; shift; exec "$@"' _ $T/opid env HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=1 perl -e '$SIG{INT}=$SIG{TERM}=$SIG{HUP}="DEFAULT"; exec @ARGV' zsh $helper -n o/r main true 2>/dev/null | { cat >/dev/null; : > $T/eof; } } &
sleep 2; kill -TERM $(cat $T/opid); sleep 2
check "after TERM a caller piping offload's stdout gets EOF within 2 s" '[[ -e $T/eof ]]'
wait 2>/dev/null

# offload wait <id> on an unfinished run sleeps OFFLOAD_POLL between status checks (it once spun on gh).
setup
# Calls at t=0 (existence check), then every 2 s from the first pass: ~6 in 9.5 s.
# A tight loop gives hundreds; napping 2x or 4x OFFLOAD_POLL gives 4 or 3.
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_POLL=2 zsh $helper wait 4242 >/dev/null 2>$T/err & p=$!
sleep 9.5
kill -TERM $p 2>/dev/null; wait $p 2>/dev/null
v=$(wc -l < $T/viewcalls 2>/dev/null || echo 0)
check "offload wait polls every OFFLOAD_POLL, not in a tight loop" '(( v >= 5 && v <= 7 )) && ! grep -q "command not found" $T/err'

# TERM to offload wait alone during its poll sleep ends it at once.
setup
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_POLL=120 perl -e '$SIG{INT}=$SIG{TERM}=$SIG{HUP}="DEFAULT"; exec @ARGV' zsh $helper wait 4242 >/dev/null 2>&1 & p=$!
sleep 2; kill -TERM $p; sleep 2
kill -0 $p 2>/dev/null && { kill -KILL $p 2>/dev/null; alive=1; } || alive=0
wait $p 2>/dev/null
check "TERM to offload wait alone ends it within 2 s" '(( alive == 0 ))'

# offload wait has the cleanup trap too: after a TERM, a caller piping its stdout gets EOF at once.
setup
{ sh -c 'echo $$ > "$1"; shift; exec "$@"' _ $T/opid env HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_POLL=20 perl -e '$SIG{INT}=$SIG{TERM}=$SIG{HUP}="DEFAULT"; exec @ARGV' zsh $helper wait 4242 2>/dev/null | { cat >/dev/null; : > $T/eof; } } &
sleep 2; kill -TERM $(cat $T/opid); sleep 2
check "after TERM a caller piping offload wait's stdout gets EOF within 2 s" '[[ -e $T/eof ]]'
wait 2>/dev/null

# Races (twice: at the base cap-1 with default -t 60 racers, and at the burst cap-1 with -t 15
# racers, so the CI check and its cache file are under the race too): six dispatchers at cap-1, all willing to wait, with a slow (0.3 s) count and a run that
# only shows up in the count once it is listed (~5 s after dispatch, as on GitHub). After 12 s
# exactly one may have dispatched; the rest are stopped with TERM.
overs=0
for spec in "5 60" "9 15" "5 60" "9 15" "5 60" "9 15"; do
  start=${spec% *} rt=${spec#* }
  setup; print $start > $T/count
  sed -i.bak 's|cat \$T/count|sleep 0.3; cat $T/count|' $T/bin/gh
  pids=()
  for k in {1..6}; do
    HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=1 OFFLOAD_CAP_POLL=1 perl -e '$SIG{INT}=$SIG{TERM}=$SIG{HUP}="DEFAULT"; exec @ARGV' zsh $helper -n -t $rt o/r main true >/dev/null 2>&1 & pids+=$!
  done
  sleep 12
  for q in $pids; do kill -TERM $q 2>/dev/null; done
  for q in $pids; do wait $q 2>/dev/null; done
  (( $(wc -l < $T/dispatched) == 1 )) || overs=$((overs+1))
done
check "six waiting dispatchers at cap-1 (base and burst): exactly one dispatch in 6 of 6 trials" '(( overs == 0 ))'

setup; print 10 > $T/count
( sleep 2; print 1 > $T/count ) &
OFFLOAD_CAP_WAIT=1 run; rc=$?
check "waits, then dispatches once a slot frees" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

# Long-run priority (2026-12-25): a long run waiting for a base slot must not be starved by short runs.
wd() { print $T/home/Projects/.offload/.long-wait; }
# a live process standing in for a waiting long run; prints its pid and writes its marker
fakewaiter() { mkdir -p $(wd); sleep 30 >/dev/null 2>&1 & local p=$!; : > $(wd)/$p; print $p; }

setup; print 7 > $T/count; w=$(fakewaiter)
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "while a long run waits, a short run does not burst" '(( rc == 75 )) && [[ ! -s $T/dispatched ]] && grep -q "long run is waiting" $T/err'
setup; print 5 > $T/count; w=$(fakewaiter)
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "while a long run waits, a short run leaves the last base slot (5 in flight)" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'
setup; print 4 > $T/count; w=$(fakewaiter)
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "while a long run waits, a short run still dispatches at 4 in flight" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'
kill $w 2>/dev/null

setup; print 7 > $T/count; mkdir -p $(wd); sleep 0.1 & dp=$!; wait $dp; : > $(wd)/$dp
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a dead waiter's marker is ignored and removed" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 && ! -e $(wd)/$dp ]]'
setup; print 7 > $T/count; mkdir -p $(wd); : > $(wd)/notapid
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a marker that is not a pid is removed" '(( rc == 0 )) && [[ ! -e $(wd)/notapid ]]'

# The starvation case itself: a long run waits at 6; short runs arrive while the count drains.
setup; print 6 > $T/count
TMO=60 OFFLOAD_CAP_WAIT=1 run & lp=$!
sleep 2.5
check "a waiting long run leaves a marker" '[[ -n $(print $(wd)/*(N)) ]]'
print 5 > $T/count
OFFLOAD_CAP_WAIT=0 run; src=$?
for _ in {1..8}; do [[ -s $T/dispatched ]] && break; sleep 0.5; done
wait $lp; lrc=$?
check "at 5 in flight the short run yields and the long run gets the slot" '(( src == 75 && lrc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'
check "the long run's marker is gone after it dispatches" '[[ -z $(print $(wd)/*(N)) ]]'

setup; print 6 > $T/count
TMO=60 OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a long run that gives up (75) leaves no marker" '(( rc == 75 )) && [[ -z $(print $(wd)/*(N)) ]]'
setup; print 10 > $T/count
OFFLOAD_CAP_WAIT=1 run & sp=$!
sleep 2.5
check "a short run waiting at the cap does not join the long-run queue" '[[ -z $(print $(wd)/*(N)) ]] && kill -0 $sp'
kill $sp 2>/dev/null; wait $sp 2>/dev/null
# Without -n offload stays to watch its run; the dispatched long run must not keep its place in the queue.
setup; print 6 > $T/count
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_POLL=1 OFFLOAD_CAP_WAIT=1 OFFLOAD_POLL=1 zsh $helper -t 60 o/r main true >/dev/null 2>$T/err & wp=$!
sleep 2.5; print 5 > $T/count
for _ in {1..10}; do [[ -s $T/dispatched ]] && break; sleep 0.5; done; sleep 1
check "a long run watching its dispatched run has left the queue" '[[ -s $T/dispatched && -z $(print $(wd)/*(N)) ]] && kill -0 $wp'
kill $wp 2>/dev/null; wait $wp 2>/dev/null

# Two long waiters: the older one is served first.
setup; print 6 > $T/count; w=$(fakewaiter); sleep 1.1
TMO=60 OFFLOAD_CAP_WAIT=1 run & lp=$!
sleep 2.5; print 5 > $T/count; sleep 3
check "a younger long waiter yields the last base slot to the older one" '[[ ! -s $T/dispatched ]]'
kill $w 2>/dev/null; wait $lp; lrc=$?
check "once the older waiter is gone the younger one dispatches" '(( lrc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

# Queue order is join order: a waiter that polls often must not lose its place to one that polls
# less often (the marker is written once, not re-touched on each poll; Verifier 2, 2026-12-25).
setup; print 6 > $T/count
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_POLL=1 OFFLOAD_CAP_WAIT=1 zsh $helper -n -t 60 o/r main true >/dev/null 2>$T/err1 & p1=$!
sleep 1.5
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_POLL=4 OFFLOAD_CAP_WAIT=1 zsh $helper -n -t 60 o/r main true >/dev/null 2>$T/err2 & p2=$!
sleep 6; print 5 > $T/count
for _ in {1..20}; do grep -q actions/runs $T/err1 $T/err2 2>/dev/null && break; sleep 0.5; done
check "of two long waiters, the one that joined first dispatches first, though it polls more often" 'grep -q actions/runs $T/err1 && ! grep -q actions/runs $T/err2'
kill $p1 $p2 2>/dev/null; wait $p1 $p2 2>/dev/null

# A TERM or INT while holding the lock (slow count) must end the run: no dispatch, no lock left.
for sig in TERM INT HUP; do
  setup; print 2 > $T/count
  sed -i.bak 's|cat \$T/count|sleep 3; cat $T/count|' $T/bin/gh 2>/dev/null || sed -i '' 's|cat \$T/count|sleep 3; cat $T/count|' $T/bin/gh
  # Start offload itself (not a subshell) with INT/TERM at default: async jobs inherit an ignored INT.
  HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=0 perl -e '$SIG{INT}=$SIG{TERM}=$SIG{HUP}="DEFAULT"; exec @ARGV' zsh $helper -n o/r main true >/dev/null 2>$T/err & p=$!
  sleep 1; kill -$sig $p; sleep 4
  kill -0 $p 2>/dev/null && { kill -KILL $p 2>/dev/null; alive=1; } || alive=0
  wait $p 2>/dev/null
  check "$sig during the count ends offload" '(( alive == 0 ))'
  check "$sig during the count does not dispatch" '[[ ! -s $T/dispatched ]]'
  check "$sig during the count leaves no lock" 'lockfree'
done
# A TERM while waiting at the cap ends it too.
setup; print 10 > $T/count
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=1 OFFLOAD_CAP_POLL=1 perl -e '$SIG{INT}=$SIG{TERM}=$SIG{HUP}="DEFAULT"; exec @ARGV' zsh $helper -n o/r main true >/dev/null 2>$T/err & p=$!
sleep 2; kill -TERM $p; sleep 3
kill -0 $p 2>/dev/null && { kill -KILL $p 2>/dev/null; alive=1; } || alive=0
wait $p 2>/dev/null
check "TERM while waiting at the cap ends offload" '(( alive == 0 )) && [[ ! -s $T/dispatched ]] && lockfree'

(( fails == 0 )) && print "all cap tests passed" || print "$fails cap test(s) failed"
exit $(( fails > 0 ))
