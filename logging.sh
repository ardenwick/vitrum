#!/bin/bash

declare -g HOSTNAME=$(
    if [[ "$USE_INTERNAL_IP" == true && -n "$SSH_CONNECTION" ]]; then
        echo "$SSH_CONNECTION" | awk '{print$3}' # client IP, client port, server IP, server port
    else
        hostname -f
    fi
)

# Logging facility
export NORMAL=$'\e[0m' BOLD=$'\e[1m' FAINT=$'\e[2m' ITALIC=$'\e[3m' UNDERLINE=$'\e[4m' REVERSED=$'\e[7m'
export RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' BLUE=$'\e[34m' MAGENTA=$'\e[35m' CYAN=$'\e[36m' WHITE=$'\e[37m' 
export BG_RED=$'\e[41m' BG_GREEN=$'\e[42m' BG_YELLOW=$'\e[43m' BG_BLUE=$'\e[44m' BG_MAGENTA=$'\e[45m' BG_CYAN=$'\e[46m' BG_WHITE=$'\e[47m'
export NC=$'\e[0m' RST=$'\e[0m'

export LOG_FD_STDOUT=11 LOG_FD_STDERR=12
eval "exec $LOG_FD_STDOUT>&1 $LOG_FD_STDERR>&2"

# level name ==> level priority number
declare -Ax LOG_LEVELS=( [TRACE]=1 [DEBUG]=10 [INFO]=20 [NOTIFY]=25 [WARN]=30 [ERROR]=40 [FATAL]=50 )
# level name ==> color escape sequence
declare -Ax LOG_COLORS=( [TRACE]="$FAINT$WHITE" [DEBUG]="$FAINT$GREEN" [INFO]="$BOLD$WHITE" [NOTIFY]="$UNDERLINE$BOLD$YELLOW" [WARN]="$BOLD$YELLOW" [ERROR]="$BOLD$RED" [FATAL]="$REVERSED$RED" )

declare -ux LOG_LEVEL=${LOG_LEVEL:-INFO}
declare -- MYPID=''

function LOG()
{
    local MYPID=${MYPID:-$BASHPID}
    local levelName=$1; shift; local s="$*"
    [[ ${LOG_LEVELS[$levelName]} ]] || return 0
    (( LOG_LEVELS[$levelName] >= LOG_LEVELS[$LOG_LEVEL] )) || return 0

    local time=$(date +'%m%d %T.%2N') color=${LOG_COLORS[$levelName]}
    echo -e "$MAGENTA$time$NC <$MAGENTA$MYPID$NC> [${color}${levelName}$NC] ${color}${s}$NC"
}

function log_trace(){ local MYPID=${MYPID:-$BASHPID}; ( set +x; LOG TRACE "$@" >&$LOG_FD_STDOUT ); }
function log_debug(){ local MYPID=${MYPID:-$BASHPID}; ( set +x; LOG DEBUG "$@" >&$LOG_FD_STDOUT ); }
function log_info(){ local MYPID=${MYPID:-$BASHPID}; ( set +x; LOG INFO "$@" >&$LOG_FD_STDOUT ); }
function log_notify(){ local MYPID=${MYPID:-$BASHPID}; ( set +x; LOG NOTIFY "$@" >&$LOG_FD_STDOUT ); }
function log_warn(){ local MYPID=${MYPID:-$BASHPID}; ( set +x; LOG WARN "$@" >&$LOG_FD_STDERR ); }
function log_warning(){ local MYPID=${MYPID:-$BASHPID}; ( set +x; LOG WARN "$@" >&$LOG_FD_STDERR ); }
function log_error(){ local MYPID=${MYPID:-$BASHPID}; ( set +x; LOG ERROR "$@" >&$LOG_FD_STDERR ); }
function log_fatal(){ local MYPID=${MYPID:-$BASHPID}; ( set +x; LOG FATAL "$@" >&$LOG_FD_STDERR ); }
