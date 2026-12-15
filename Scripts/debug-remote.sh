#!/bin/bash
# Sends one command to a running debug build of the app (see
# App/Debug/DebugRemote.swift):   Scripts/debug-remote.sh volume com.apple.Music 0.5
osascript -l JavaScript -e 'function run(argv) { ObjC.import("Foundation"); $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately("dev.wavelane.debug", argv.join(" "), $(), true) }' "$@"
