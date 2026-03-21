#!/bin/bash

## =============================================================== ##
## Script name     : ssh-key-provision.sh                         ##
## Script version  : 1.5.0                                         ##
## Script creator  : Szatai Zalán                                  ##
## Script created  : 2026.03.04.                                   ##
## Last modified by: Szatai Zalán                                  ##
## Last modified   : 2026.03.21.                                   ##
## =============================================================== ##

#####################################################################
## COLOUR DEFINITIONS
#####################################################################
COL_RESET=$'\033[0m'
COL_GREEN=$'\033[0;32m'
COL_RED=$'\033[0;31m'
COL_YELLOW=$'\033[1;33m'
COL_CYAN=$'\033[0;36m'

#####################################################################
## CONFIGURATION AND VARIABLES
## SCRIPT_DIR is resolved to the absolute path of the script itself
## so the log file is always created next to the script, regardless
## of which directory the user invokes it from.
##
## DEFAULT_KEY_PATH is auto-detected from ~/.ssh, preferring
## ed25519 (modern standard) over rsa over ecdsa.
#####################################################################
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${SCRIPT_DIR}/ssh_provision.log"
CURRENT_USER=$(whoami)

## Auto-detect the best available public key
DEFAULT_KEY_PATH=""
for KEY_CANDIDATE in \
    "$HOME/.ssh/id_ed25519.pub" \
    "$HOME/.ssh/id_rsa.pub" \
    "$HOME/.ssh/id_ecdsa.pub"; do
    if [[ -f "$KEY_CANDIDATE" ]]; then
        DEFAULT_KEY_PATH="$KEY_CANDIDATE"
        break
    fi
done

## Runtime parameters — populated by argument parsing below
KEY_PATH="$DEFAULT_KEY_PATH"
KEY_TYPE="ed25519"
KEY_PASSPHRASE=""
GEN_KEY_NAME=""
REMOTE_USER="$CURRENT_USER"
TARGET_HOST=""
HOST_LIST_FILE=""
PARALLEL_MAX=1
TEST_MODE="off"
DRY_TEST_MODE="off"
CONFIRM_MISMATCH="off"

#####################################################################
## HELP FUNCTION
## Exits with 0 — an intentional help call is not an error.
#####################################################################
show_help() {
    cat << EOF

Usage: ./ssh-key-provision.sh [OPTIONS]

Target (at least one required):
  -hn <hostname>       Single target host.
  -l  <file>           File containing a list of target hosts
                       (blank lines and # comments are ignored).

Key options:
  -k  <path>           Path to an existing public key to provision.
                       Default: auto-detected (~/.ssh/id_ed25519.pub,
                       id_rsa.pub, or id_ecdsa.pub — whichever exists first).
  -kg <name>           Generate a new key pair named <name> and use it.
                       Key files: ~/.ssh/<name> and ~/.ssh/<name>.pub
  -kt <type>           Key type for -kg. Options: ed25519 (default), rsa, ecdsa.
                       RSA uses 4096 bits. ECDSA uses 521 bits (nistp521).
  -kp <passphrase>     Passphrase for the generated key.
                       Default: empty (no passphrase).

Connection options:
  -u  <user>           Remote username. Default: current user ($CURRENT_USER).

Execution options:
  -parallel <N>        Process N hosts concurrently. Default: 1 (sequential).
                       In parallel mode, each host's output is buffered and
                       printed as a complete block to keep results readable.
  -test                Dry run with network calls: checks SSH connectivity
                       and reports what would happen, but does not copy any key.
  -dry-test            Dry run without network calls: prints the plan only.
  -confirm-on-mismatch Prompt before removing a conflicting host key from
                       known_hosts. Default: auto-remove and retry silently.

  -h, -help            Show this help message.

Log file: $LOG_FILE

Notes:
  - Host key conflicts (REMOTE HOST IDENTIFICATION HAS CHANGED) are handled
    automatically: the old entry is removed via ssh-keygen -R and the copy
    is retried once. Use -confirm-on-mismatch to require approval first.
  - Both -hn and -l can be used together in one run.
  - -test and -dry-test are mutually exclusive. Each can be combined with -parallel individually.

EOF
    exit 0
}

#####################################################################
## ARGUMENT PARSING
## Flag-based parsing with a while/case loop.
## A bare positional argument is accepted as the target host for
## convenience, but only if no -hn or -l has been provided yet.
#####################################################################
while [[ $# -gt 0 ]]; do
    case $1 in
        -hn)                 TARGET_HOST="$2";      shift 2 ;;
        -u)                  REMOTE_USER="$2";       shift 2 ;;
        -l)                  HOST_LIST_FILE="$2";    shift 2 ;;
        -k)                  KEY_PATH="$2";          shift 2 ;;
        -kg)                 GEN_KEY_NAME="$2";      shift 2 ;;
        -kt)                 KEY_TYPE="$2";          shift 2 ;;
        -kp)                 KEY_PASSPHRASE="$2";    shift 2 ;;
        -parallel)           PARALLEL_MAX="$2";      shift 2 ;;
        -test)               TEST_MODE="on";         shift 1 ;;
        -dry-test)           DRY_TEST_MODE="on";     shift 1 ;;
        -confirm-on-mismatch) CONFIRM_MISMATCH="on"; shift 1 ;;
        -h|-help)            show_help ;;
        *)
            ## Accept a bare positional argument as the target host
            ## if no explicit host or list has been set yet
            if [[ -z "$TARGET_HOST" && -z "$HOST_LIST_FILE" ]]; then
                TARGET_HOST="$1"; shift
            else
                echo "${COL_RED}ERROR: Unknown option or unexpected argument: $1${COL_RESET}"
                echo "Use -h for help."
                exit 1
            fi
            ;;
    esac
done

if [[ "$TEST_MODE" == "on" && "$DRY_TEST_MODE" == "on" ]]; then
    echo "${COL_RED}ERROR: -test and -dry-test cannot be used together.${COL_RESET}"
    echo "Use -test for a connectivity check with network calls, or -dry-test for a plan-only run."
    exit 1
fi

if [[ -n "$PARALLEL_MAX" && ! "$PARALLEL_MAX" =~ ^[1-9][0-9]*$ ]]; then
    echo "${COL_RED}ERROR: -parallel requires a positive integer (got: ${PARALLEL_MAX}).${COL_RESET}"
    exit 1
fi

#####################################################################
## KEY GENERATION
## Runs before the pre-flight key check so the generated key is
## available when validation runs. Exits if a key with the requested
## name already exists to prevent accidental overwrites.
## RSA: 4096 bits. ECDSA: 521 bits (nistp521). ed25519: no bit flag.
#####################################################################
if [[ -n "$GEN_KEY_NAME" ]]; then
    GEN_KEY_PATH="$HOME/.ssh/${GEN_KEY_NAME}"

    if [[ -f "$GEN_KEY_PATH" ]]; then
        echo "${COL_RED}ERROR: Key already exists: ${GEN_KEY_PATH}${COL_RESET}"
        echo "Remove it first or choose a different name with -kg."
        exit 1
    fi

    echo "Generating ${KEY_TYPE} key pair: ${GEN_KEY_PATH}"
    case "$KEY_TYPE" in
        ed25519) ssh-keygen -t ed25519          -f "$GEN_KEY_PATH" -N "$KEY_PASSPHRASE" ;;
        rsa)     ssh-keygen -t rsa     -b 4096  -f "$GEN_KEY_PATH" -N "$KEY_PASSPHRASE" ;;
        ecdsa)   ssh-keygen -t ecdsa   -b 521   -f "$GEN_KEY_PATH" -N "$KEY_PASSPHRASE" ;;
        *)
            echo "${COL_RED}ERROR: Unknown key type '${KEY_TYPE}'. Supported: ed25519, rsa, ecdsa.${COL_RESET}"
            exit 1
            ;;
    esac

    if [[ $? -ne 0 ]]; then
        echo "${COL_RED}ERROR: Key generation failed.${COL_RESET}"
        exit 1
    fi

    KEY_PATH="${GEN_KEY_PATH}.pub"
    echo "${COL_GREEN}Key generated: ${KEY_PATH}${COL_RESET}"
    echo ""
fi

#####################################################################
## PRE-FLIGHT CHECKS
## Validates all required inputs before any network work begins.
#####################################################################

## Ensure at least one target was given
if [[ -z "$TARGET_HOST" && -z "$HOST_LIST_FILE" ]]; then
    echo "${COL_RED}ERROR: No target specified. Use -hn <host> or -l <file>.${COL_RESET}"
    echo "Use -h for help."
    exit 1
fi

## Ensure the host list file exists if one was specified
if [[ -n "$HOST_LIST_FILE" && ! -f "$HOST_LIST_FILE" ]]; then
    echo "${COL_RED}ERROR: Host list file not found: ${HOST_LIST_FILE}${COL_RESET}"
    exit 1
fi

## Ensure a public key is available
if [[ -z "$KEY_PATH" ]]; then
    echo "${COL_RED}ERROR: No public key found in ~/.ssh and none specified.${COL_RESET}"
    echo "Generate one with -kg <name> or specify one with -k <path>."
    exit 1
fi

if [[ ! -f "$KEY_PATH" ]]; then
    echo "${COL_RED}ERROR: Public key file not found: ${KEY_PATH}${COL_RESET}"
    exit 1
fi

## Record the current log file line count so the end summary can
## count only entries written during this run, not previous runs
LOG_START_LINE=$(wc -l < "$LOG_FILE" 2>/dev/null || echo 0)

## Write a session start marker to the log
{
    echo ""
    echo "===== ssh-key-provision run started: $(date '+%Y-%m-%d %H:%M:%S') ====="
    echo "  User: ${REMOTE_USER} | Key: ${KEY_PATH} | Parallel: ${PARALLEL_MAX}"
    echo "  Test: ${TEST_MODE} | Dry-test: ${DRY_TEST_MODE}"
} >> "$LOG_FILE"

#####################################################################
## LOG EVENT FUNCTION
## Writes a structured, pipe-delimited entry to the log file.
## Uses flock for safe concurrent writes in parallel mode so that
## simultaneous background jobs cannot interleave their log lines.
#####################################################################
log_event() {
    local status="$1"
    local target="$2"
    local used_key="$3"
    (
        flock -x 200
        echo "$(date '+%Y-%m-%d %H:%M:%S') | User: ${CURRENT_USER} | Target: ${target} | Key: ${used_key} | Status: ${status}" >> "$LOG_FILE"
    ) 200>"${LOG_FILE}.lock"
}

#####################################################################
## ATTEMPT COPY FUNCTION (internal)
## Runs ssh-copy-id and classifies the result.
## Called by do_ssh_copy, and recursively called once after a host
## key conflict has been resolved. The is_retry flag prevents infinite
## recursion — we only ever retry once after a key reset.
##
## StrictHostKeyChecking=no is used because this is a provisioning
## tool that intentionally connects to potentially new or re-keyed
## hosts. The host key conflict workflow (ssh-keygen -R + retry)
## handles changed keys explicitly rather than relying on SSH prompts.
#####################################################################
_attempt_copy() {
    local remote_user="$1"
    local remote_host="$2"
    local is_retry="${3:-no}"

    local output
    output=$(ssh-copy-id \
        -o StrictHostKeyChecking=no \
        -o ConnectTimeout=10 \
        -i "$KEY_PATH" \
        "${remote_user}@${remote_host}" 2>&1)
    local exit_code=$?

    ## HOST KEY CONFLICT DETECTION
    ## If ssh-copy-id fails because the remote host's key has changed
    ## (e.g. OS reinstall, new SSH host keys), remove the stale entry
    ## from the local known_hosts and retry once.
    if [[ $exit_code -ne 0 && "$is_retry" == "no" ]]; then
        if echo "$output" | grep -qiE "IDENTIFICATION HAS CHANGED|Host key verification failed"; then

            if [[ "$CONFIRM_MISMATCH" == "on" ]]; then
                read -r -p "  Host key conflict detected on ${remote_host}. Remove old key and retry? (y/n): " mismatch_ans < /dev/tty
                if [[ "$mismatch_ans" != "y" ]]; then
                    echo "${COL_YELLOW}[SKIPPED]${COL_RESET}  ${remote_host}: mismatch not resolved by user choice."
                    log_event "MISMATCH-SKIPPED" "${remote_user}@${remote_host}" "$KEY_PATH"
                    return
                fi
            fi

            ## Remove the conflicting known_hosts entry and retry
            echo "${COL_YELLOW}[HOST KEY UPDATED]${COL_RESET} ${remote_host}: stale host key removed from known_hosts, retrying..."
            ssh-keygen -R "$remote_host" >> "$LOG_FILE" 2>&1
            log_event "HOST-KEY-REMOVED" "${remote_user}@${remote_host}" "$KEY_PATH"
            _attempt_copy "$remote_user" "$remote_host" "yes"
            return
        fi
    fi

    ## RESULT CLASSIFICATION
    if [[ $exit_code -eq 0 ]]; then
        if echo "$output" | grep -qiE "skipped|already exist"; then
            echo "${COL_CYAN}[EXISTS]${COL_RESET}  ${remote_host}: key already present — no changes made."
            log_event "ALREADY-EXISTS" "${remote_user}@${remote_host}" "$KEY_PATH"
        else
            echo "${COL_GREEN}[COPIED]${COL_RESET}  ${remote_host}: key successfully provisioned."
            log_event "COPIED" "${remote_user}@${remote_host}" "$KEY_PATH"
        fi
    else
        echo "${COL_RED}[FAILED]${COL_RESET}  ${remote_host}: connection or copy failed."
        ## Print the last two lines of ssh-copy-id output as context
        echo "  Detail: $(echo "$output" | grep -v "^$" | tail -n 2)"
        log_event "FAILED" "${remote_user}@${remote_host}" "$KEY_PATH"
    fi
}

#####################################################################
## DO SSH COPY FUNCTION
## Entry point for processing one host. Handles all run modes:
##   DRY-TEST — print plan, no network
##   TEST      — check connectivity, print plan, no key copy
##   NORMAL    — provision the key via _attempt_copy
##
## The password prompt notice is printed unconditionally in normal
## mode so the user is never left wondering which host is asking for
## credentials when ssh-copy-id prompts.
#####################################################################
do_ssh_copy() {
    local remote_user="$1"
    local remote_host="$2"

    echo "---"
    echo "Host : ${remote_host}"
    echo "User : ${remote_user}"
    echo "Key  : ${KEY_PATH}"

    ## DRY-TEST MODE — no network calls, print plan only
    if [[ "$DRY_TEST_MODE" == "on" ]]; then
        echo "${COL_CYAN}[DRY-TEST]${COL_RESET} Would provision key to ${remote_user}@${remote_host} — no network call made."
        log_event "DRY-TEST" "${remote_user}@${remote_host}" "$KEY_PATH"
        return
    fi

    ## TEST MODE — check SSH connectivity, report, do not copy
    if [[ "$TEST_MODE" == "on" ]]; then
        echo -n "  Connectivity check... "
        if ssh -q -o ConnectTimeout=10 -o BatchMode=yes \
               "${remote_user}@${remote_host}" "true" 2>/dev/null; then
            echo "${COL_GREEN}reachable${COL_RESET}"
            echo "${COL_CYAN}[TEST]${COL_RESET} Would provision key to ${remote_user}@${remote_host} — no copy performed."
            log_event "TEST-REACHABLE" "${remote_user}@${remote_host}" "$KEY_PATH"
        else
            echo "${COL_RED}unreachable${COL_RESET}"
            echo "${COL_RED}[TEST]${COL_RESET} Host not reachable: ${remote_host}"
            log_event "TEST-UNREACHABLE" "${remote_user}@${remote_host}" "$KEY_PATH"
        fi
        return
    fi

    ## NORMAL MODE — print a clear password prompt notice so the user
    ## knows exactly which account they are authenticating to if
    ## ssh-copy-id asks for a password
    echo ""
    echo "  If prompted for a password, enter the password for:"
    echo "  >>> ${remote_user}@${remote_host} <<<"
    echo ""

    _attempt_copy "$remote_user" "$remote_host"
}

#####################################################################
## PROCESS HOST WRAPPER
## In sequential mode: calls do_ssh_copy directly (real-time output).
## In parallel mode: runs do_ssh_copy in a subshell whose stdout is
## captured to a per-host temp file, then printed as a complete block
## when the job finishes. This prevents interleaved output from
## concurrent jobs while still running them simultaneously.
#####################################################################
process_host() {
    local remote_user="$1"
    local remote_host="$2"

    if [[ $PARALLEL_MAX -gt 1 ]]; then
        local temp_out
        temp_out=$(mktemp /tmp/sshprov_XXXXXX)
        (
            do_ssh_copy "$remote_user" "$remote_host"
        ) > "$temp_out" 2>&1
        ## Print the complete buffered output as one atomic block
        cat "$temp_out"
        rm -f "$temp_out"
    else
        do_ssh_copy "$remote_user" "$remote_host"
    fi
}

#####################################################################
## MAIN EXECUTION
## Builds the full target list from -hn and/or -l, then processes
## each host sequentially or in parallel.
## In parallel mode, a semaphore (polling jobs -r -p) limits the
## number of concurrent jobs to PARALLEL_MAX without requiring
## bash 4.3+ (wait -n).
#####################################################################
echo ""
echo "${COL_CYAN}===== ssh-key-provision =====${COL_RESET}"
echo "User     : ${REMOTE_USER}"
echo "Key      : ${KEY_PATH}"
echo "Parallel : ${PARALLEL_MAX}"
[[ "$TEST_MODE"     == "on" ]] && echo "${COL_CYAN}Mode     : TEST (connectivity check, no copy)${COL_RESET}"
[[ "$DRY_TEST_MODE" == "on" ]] && echo "${COL_CYAN}Mode     : DRY-TEST (no network, no copy)${COL_RESET}"
echo ""

## Build the target array from all sources
declare -a HOST_TARGETS=()

if [[ -n "$TARGET_HOST" ]]; then
    HOST_TARGETS+=("$TARGET_HOST")
fi

if [[ -n "$HOST_LIST_FILE" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" =~ ^# ]] && continue
        HOST_TARGETS+=("$line")
    done < "$HOST_LIST_FILE"
fi

## Process each host
for HOST in "${HOST_TARGETS[@]}"; do
    if [[ $PARALLEL_MAX -gt 1 ]]; then
        ## In parallel mode, wait if already at the concurrency limit
        while [[ $(jobs -r -p | wc -l) -ge $PARALLEL_MAX ]]; do
            sleep 0.2
        done
        echo "${COL_CYAN}[QUEUED]${COL_RESET} ${HOST}"
        process_host "$REMOTE_USER" "$HOST" &
    else
        process_host "$REMOTE_USER" "$HOST"
    fi
done

## Wait for all background jobs to finish before printing the summary
wait

#####################################################################
## SUMMARY
## Counts are read from the log file, limited to entries written
## during this run only (lines after LOG_START_LINE).
#####################################################################
THIS_RUN_LOG=$(tail -n "+$((LOG_START_LINE + 1))" "$LOG_FILE" 2>/dev/null)

COUNT_COPIED=$(echo "$THIS_RUN_LOG"  | grep -cF "| Status: COPIED"          || true)
COUNT_EXISTS=$(echo "$THIS_RUN_LOG"  | grep -cF "| Status: ALREADY-EXISTS"  || true)
COUNT_FIXED=$(echo "$THIS_RUN_LOG"   | grep -cF "| Status: HOST-KEY-REMOVED" || true)
COUNT_FAILED=$(echo "$THIS_RUN_LOG"  | grep -cF "| Status: FAILED"          || true)

echo ""
echo "============================="
echo "Summary"
echo "============================="
echo "  Keys copied     : ${COUNT_COPIED}"
echo "  Already existed : ${COUNT_EXISTS}"
echo "  Host keys fixed : ${COUNT_FIXED}"
echo "  Failed          : ${COUNT_FAILED}"
echo "  Log             : ${LOG_FILE}"
echo ""
