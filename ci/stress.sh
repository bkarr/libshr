#!/bin/sh
# Run the three stress harnesses, each configuration ROUNDS times (default
# 3), the sizes those in CLAUDE.md. A run fails on a non-zero exit, or on
# taking longer than LIMIT seconds (default 300), which it reports as HUNG.
# Run from the top of the tree after `make all`.

ROUNDS=${ROUNDS:-3}
LIMIT=${LIMIT:-300}
failed=0

run() {
    start=$(date +%s)
    timeout "$LIMIT" "$@" > stress.out 2>&1
    rc=$?
    secs=$(( $(date +%s) - start ))
    if [ $rc -eq 0 ]; then
        echo "ok     ${secs}s  $*"
    else
        if [ $rc -eq 124 ] || [ $rc -eq 143 ]; then   # coreutils, busybox
            echo "HUNG   ${secs}s  $*"
        else
            echo "FAILED ${secs}s  $* (exit $rc)"
        fi
        tail -20 stress.out
        failed=1
    fi
}

q=shrq_harness/shrq_harness
m=shrmap_harness/shrmap_harness
s=shrsl_harness/shrsl_harness

# The queue harness takes <cpus> <threads per cpu>, half of them writers,
# and refuses more cpus than are online (CI runners have 4). Ask for at most
# CAP cpus, with enough threads per cpu for TOTAL in all, kept even.
cpus=$(nproc)
qargs() {   # CAP TOTAL
    c=$(( cpus < $1 ? cpus : $1 ))
    t=$(( ($2 + c - 1) / c ))
    if [ $(( c * t % 2 )) -ne 0 ]; then
        t=$(( t + 1 ))
    fi
    echo "$c $t"
}
qbig=$(qargs 8 32)      # 8 4 with 8 cpus or more
qpeek=$(qargs 4 8)      # 4 2 with 4 cpus or more
qlifo=$(qargs 4 4)      # 4 1: a thread per cpu, or the barrier only waits

i=1
while [ $i -le "$ROUNDS" ]; do
    echo "--- round $i of $ROUNDS"
    run $q $qbig 530000
    run $q -1 $qbig 530000
    run $q -p $qpeek 200000
    run $q -l $qlifo 100000
    run ${q%_harness}_killtest
    run $m 8 2000 200000
    run $m 8 20000 200000 4194304
    run $m -f 8 20000 200000 4194304
    run $m -s 8 20000 200000
    run $m -w 8 2000 200000
    run $m -1 -s -w 8 20000 200000
    run $s 8 2000 200000
    run $s -p 8 2000 200000
    run $s -s 8 20000 200000
    run $s 8 20000 200000 1048576
    run $s -h -p 8 20000 200000 1048576
    run $s -f 8 20000 200000 1048576
    run $s -1 -s 8 20000 200000
    i=$(( i + 1 ))
done

rm -f stress.out
exit $failed
