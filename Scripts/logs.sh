#!/bin/zsh
# Shows our log lines. Usage: logs.sh [10m]
/usr/bin/log show --last "${1:-10m}" --info --style compact --predicate 'subsystem == "com.gtharp.gtsavers"'
