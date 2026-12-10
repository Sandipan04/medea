#!/usr/bin/env fish
# Launches the Linux release build with libgcc_s preloaded to dodge the
# libluajit vs libflutter_linux_gtk.so `_Unwind_RaiseException` SIGSEGV.
# Any extra args are forwarded to `flutter run` (e.g. `./run_linux.fish --verbose`).
cd ~/My_Codes/medea/app
or exit 1
env LD_PRELOAD=/usr/lib/libgcc_s.so.1 flutter run -d linux --release $argv
