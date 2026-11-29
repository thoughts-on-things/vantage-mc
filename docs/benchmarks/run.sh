#!/bin/bash
# Interleaved timed runs. Output wiped before each run; assets/resource caches kept.
J=/usr/lib/jvm/java-25-openjdk-amd64/bin/java
R=/tmp/bench/results.txt
for i in 1 2 3; do
  rm -rf /tmp/bench/vmap; sync
  /usr/bin/time -f "vantage run$i WALL %e s MAXRSS %M KB USER %U SYS %S" -a -o $R /home/user/vantage-mc/zig-out/bin/vantage render /tmp/bench/world85 --out /tmp/bench/vmap --threads 4 > /tmp/bench/v$i.log 2>&1
  du -sb /tmp/bench/vmap | sed "s/^/vantage run$i bytes /" >> $R
  rm -rf /tmp/bench/bm/run/web/maps; sync
  (cd /tmp/bench/bm/run && /usr/bin/time -f "bluemap run$i WALL %e s MAXRSS %M KB USER %U SYS %S" -a -o $R $J -Xmx4g -cp ../patch:../bluemap-5.29-cli.jar de.bluecolored.bluemap.cli.BlueMapCLI -r > /tmp/bench/b$i.log 2>&1)
  du -sb /tmp/bench/bm/run/web/maps | sed "s/^/bluemap run$i bytes /" >> $R
done
echo DONE >> $R
