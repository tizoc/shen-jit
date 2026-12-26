#!/bin/sh
# Every module in lib/ loads in the executable with stlib, each in a process of its own, and stlib's
# functions named as some of theirs work afterwards. Then the names that modules are read against.
# Usage, from the repository's root: tests/stlib-modules.sh path/to/shen-jit-stlib
shen=$1
loaded=0
status=0
for file in $(find lib -name '*.shenmod' | LC_ALL=C sort); do
    module=${file#lib/}
    module=${module%.shenmod}
    out=$("$shen" eval -m "$module" \
      -e '[stlib (find (/. X (> X 1)) [1 2 3]) (count 1 [1 2 1]) (trim [1] [1 2 1])]' < /dev/null 2>&1 | tr -d '\r')
    case "$out" in
      *'[stlib 2 2 [2]]') loaded=$((loaded + 1)) ;;
      *'which this build lacks'*) ;; # a static build has no FFI
      *) echo "FAIL $module beside stlib: $(echo "$out" | tail -1)"; status=1 ;;
    esac
done
echo "$loaded modules loaded beside stlib"
[ "$loaded" -gt 0 ] || status=1
"$shen" eval -l tests/stlib-modules.shen < /dev/null 2>&1 | tr -d '\r' | grep -a '^FAIL \|^[0-9]* passed\|uncaught' |
  awk '{ print } END { exit !/ 0 failed/ }' || status=1
exit $status
