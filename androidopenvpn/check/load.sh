#!/bin/sh
# On the device, for emulator.sh: sends and fetches as much as goes through, until /data/local/tmp/vpnsync-load is gone.
s=$1 on=/data/local/tmp/vpnsync-load
fetch() { while [ -e $on ]; do printf 'GET /100000000 HTTP/1.0\r\n\r\n' | timeout 4 nc -w 2 "$s" 8000 >/dev/null 2>&1; sleep 0.02; done; }
send() { while [ -e $on ]; do timeout 4 nc -w 2 "$s" 8002 </dev/zero >/dev/null 2>&1; sleep 0.02; done; }
throw() { while [ -e $on ]; do timeout 2 nc -u -w 1 "$s" 9 </dev/zero >/dev/null 2>&1; sleep 0.02; done; }
fetch & fetch & send & send & throw & wait
