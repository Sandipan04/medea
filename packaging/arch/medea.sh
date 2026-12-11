#!/bin/sh
export LD_PRELOAD="/usr/lib/libgcc_s.so.1${LD_PRELOAD:+:$LD_PRELOAD}"
exec /opt/medea/medea "$@"
