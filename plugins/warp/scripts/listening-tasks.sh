#!/bin/bash
# Finds the Claude Code background tasks that listen on a TCP port.
#
# Claude Code sends a background task's output to <...>/tasks/<task id>.output, so the processes
# holding that file, and everything they started, belong to the task.
#
# Usage:
#   source "$SCRIPT_DIR/listening-tasks.sh"
#   listening_task_ids    # one task id per line

listening_task_ids() {
    {
        lsof -nP -iTCP -sTCP:LISTEN -Fp | sed -n 's/^p/listen /p'
        lsof -nP -a -u "$(id -u)" -d 1,2 -Fpn |
            sed -n -e 's/^p/holder /p' -e 's|^n.*/tasks/\([^/ ]*\)\.output$|task \1|p'
        ps -axo pid=,ppid= | sed 's/^/process /'
    } | awk '
        $1 == "listen" { listening[$2] }
        $1 == "holder" { holder = $2 }
        $1 == "task" { task[holder] = $2 }
        $1 == "process" { parent[$2] = $3 }
        END {
            for (pid in listening)
                for (p = pid; p + 0 > 1; p = parent[p])
                    if (p in task) { print task[p]; break }
        }' | sort -u
}
