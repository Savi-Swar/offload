#!/bin/zsh
# Tests the in-flight cap gate in scripts/offload with a stub gh (no network).
# Run: zsh tests/cap_test.zsh   (exit 0 = all pass)
set -u
here=${0:A:h}; helper=$here/../scripts/offload
fails=0
check() { if eval "$2"; then print "ok   $1"; else print "FAIL $1"; fails=$((fails+1)); fi }

setup() {
  T=$(mktemp -d); mkdir -p $T/bin $T/home
  print 0 > $T/count; : > $T/dispatched
  cat > $T/bin/gh <<STUB
#!/bin/zsh
T=$T
case "\$*" in
  api*) print 0123456789abcdef0123456789abcdef01234567 ;;
  *"run list"*"--json status"*) [[ -f \$T/countfail ]] && exit 1; cat \$T/count ;;
  *"workflow run"*) print x >> \$T/dispatched; print \$(( \$(cat \$T/count) + 1 )) > \$T/count ;;
  *"run list"*displayTitle*) print 4242 ;;
  *) exit 0 ;;
esac
STUB
  chmod +x $T/bin/gh
}
run() { HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_POLL=1 zsh $helper -n o/r main true >/dev/null 2>$T/err; }
lockdir() { print $T/home/Projects/.offload/.dispatch.lock; }

setup; print 2 > $T/count
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "below the cap dispatches" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'
check "lock released after dispatch" '[[ ! -d $(lockdir) ]]'

setup; print 6 > $T/count
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "at the cap exits 75" '(( rc == 75 ))'
check "at the cap does not dispatch" '[[ ! -s $T/dispatched ]]'
check "lock released after refusal" '[[ ! -d $(lockdir) ]]'

setup; print 3 > $T/count
OFFLOAD_MAX=3 OFFLOAD_CAP_WAIT=0 run; rc=$?
check "OFFLOAD_MAX is honoured" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'

setup; touch $T/countfail
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "unreadable count never dispatches" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'

setup; mkdir -p $(lockdir)
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a fresh foreign lock blocks" '(( rc == 75 )) && [[ ! -s $T/dispatched ]]'
check "a foreign lock is not removed" '[[ -d $(lockdir) ]]'

setup; mkdir -p $(lockdir); touch -t 202001010000 $(lockdir)
OFFLOAD_CAP_WAIT=0 run; rc=$?
check "a stale lock is taken over" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

setup; print 5 > $T/count
OFFLOAD_CAP_WAIT=0 run & p1=$!
OFFLOAD_CAP_WAIT=0 run & p2=$!
wait $p1; wait $p2
check "two racing dispatchers at cap-1: exactly one dispatches" '[[ $(wc -l < $T/dispatched) -eq 1 ]]'

setup; print 6 > $T/count
( sleep 2; print 1 > $T/count ) &
OFFLOAD_CAP_WAIT=1 run; rc=$?
check "waits, then dispatches once a slot frees" '(( rc == 0 )) && [[ $(wc -l < $T/dispatched) -eq 1 ]]'

# A TERM or INT while holding the lock (slow count) must end the run: no dispatch, no lock left.
for sig in TERM INT; do
  setup; print 2 > $T/count
  sed -i.bak 's|cat \$T/count|sleep 3; cat $T/count|' $T/bin/gh 2>/dev/null || sed -i '' 's|cat \$T/count|sleep 3; cat $T/count|' $T/bin/gh
  # Start offload itself (not a subshell) with INT/TERM at default: async jobs inherit an ignored INT.
  HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=0 perl -e '$SIG{INT}=$SIG{TERM}="DEFAULT"; exec @ARGV' zsh $helper -n o/r main true >/dev/null 2>$T/err & p=$!
  sleep 1; kill -$sig $p; sleep 4
  kill -0 $p 2>/dev/null && { kill -KILL $p 2>/dev/null; alive=1; } || alive=0
  wait $p 2>/dev/null
  check "$sig during the count ends offload" '(( alive == 0 ))'
  check "$sig during the count does not dispatch" '[[ ! -s $T/dispatched ]]'
  check "$sig during the count leaves no lock" '[[ ! -d $(lockdir) ]]'
done
# A TERM while waiting at the cap ends it too.
setup; print 6 > $T/count
HOME=$T/home PATH=$T/bin:$PATH OFFLOAD_CAP_WAIT=1 OFFLOAD_CAP_POLL=1 perl -e '$SIG{INT}=$SIG{TERM}="DEFAULT"; exec @ARGV' zsh $helper -n o/r main true >/dev/null 2>$T/err & p=$!
sleep 2; kill -TERM $p; sleep 3
kill -0 $p 2>/dev/null && { kill -KILL $p 2>/dev/null; alive=1; } || alive=0
wait $p 2>/dev/null
check "TERM while waiting at the cap ends offload" '(( alive == 0 )) && [[ ! -s $T/dispatched ]] && [[ ! -d $(lockdir) ]]'

(( fails == 0 )) && print "all cap tests passed" || print "$fails cap test(s) failed"
exit $(( fails > 0 ))
