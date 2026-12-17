
#!/bin/bash

# ==========================================================
# LONGHORN PERFORMANCE TEST ORCHESTRATOR
# Swingbench CharBench + IOSTAT
#
# Concurrency: 30 to 300, increment 30
# Duration:     30 minutes per test
# IOSTAT:       iostat -xt 1
# ==========================================================

set -u

# ----------------------------------------------------------
# CONFIGURATION
# ----------------------------------------------------------

START_USERS=30
END_USERS=300
USER_INCREMENT=30

TEST_DURATION="30m"
IOSTAT_INTERVAL=1

CHARBENCH="./charbench"
CONFIG="../configs/SOE_Server_Side_V2.xml"

CONNECT_STRING="//localhost:1521/test_pdb"
DB_USER="soe"

RESULT_DIR="/tmp/swingbench-results"

# ----------------------------------------------------------
# CREATE RESULT DIRECTORY
# ----------------------------------------------------------

mkdir -p "$RESULT_DIR"

# ----------------------------------------------------------
# PRECHECKS
# ----------------------------------------------------------

if [ ! -x "$CHARBENCH" ]; then
    echo "ERROR: Charbench not found: $CHARBENCH"
    exit 1
fi

if [ ! -f "$CONFIG" ]; then
    echo "ERROR: Swingbench config not found: $CONFIG"
    exit 1
fi

if ! command -v iostat >/dev/null 2>&1; then
    echo "ERROR: iostat not installed."
    exit 1
fi

if ! command -v timeout >/dev/null 2>&1; then
    echo "ERROR: timeout not available."
    exit 1
fi

# ----------------------------------------------------------
# DATABASE PASSWORD
# ----------------------------------------------------------

read -rsp "Enter SOE database password: " DB_PASSWORD
echo

if [ -z "$DB_PASSWORD" ]; then
    echo "ERROR: Database password is empty."
    exit 1
fi

# ----------------------------------------------------------
# GLOBAL PROCESS VARIABLES
# ----------------------------------------------------------

IO_PID=""
SB_PID=""
TAIL_PID=""

STOP_REQUESTED=0

# ----------------------------------------------------------
# CLEANUP FUNCTION
# ----------------------------------------------------------

cleanup() {

    echo
    echo "=========================================="
    echo "CLEANING UP PROCESSES"
    echo "=========================================="

    if [ -n "$TAIL_PID" ]; then
        kill "$TAIL_PID" 2>/dev/null || true
        wait "$TAIL_PID" 2>/dev/null || true
    fi

    if [ -n "$SB_PID" ]; then
        kill -INT "$SB_PID" 2>/dev/null || true
        wait "$SB_PID" 2>/dev/null || true
    fi

    if [ -n "$IO_PID" ]; then
        kill -INT "$IO_PID" 2>/dev/null || true
        wait "$IO_PID" 2>/dev/null || true
    fi

    echo "Cleanup complete."

}

handle_interrupt() {

    echo
    echo "INTERRUPT RECEIVED."
    STOP_REQUESTED=1

    cleanup

    exit 130

}

trap handle_interrupt INT TERM

# ----------------------------------------------------------
# TEST HEADER
# ----------------------------------------------------------

START_TIME=$(date +%s)

echo
echo "=================================================="
echo " LONGHORN AUTOMATED PERFORMANCE TEST"
echo "=================================================="

echo "Start users     : $START_USERS"
echo "End users       : $END_USERS"
echo "Increment       : $USER_INCREMENT"
echo "Test duration   : $TEST_DURATION"
echo "IOSTAT interval : ${IOSTAT_INTERVAL}s"
echo "Database        : $CONNECT_STRING"
echo "Results         : $RESULT_DIR"

echo "=================================================="

# ----------------------------------------------------------
# MAIN TEST LOOP
# ----------------------------------------------------------

for USERS in $(seq "$START_USERS" "$USER_INCREMENT" "$END_USERS")
do

    if [ "$STOP_REQUESTED" -eq 1 ]; then
        break
    fi

    echo
    echo "=================================================="
    echo " STARTING TEST: $USERS CONCURRENT USERS"
    echo "=================================================="

    # ------------------------------------------------------
    # FILE NAMES
    # ------------------------------------------------------

    IO_LOG="$RESULT_DIR/io${USERS}users.io"

    SB_LOG="$RESULT_DIR/soe_${USERS}users.log"

    XML_LOG="$RESULT_DIR/soe_${USERS}users.xml"

    rm -f "$IO_LOG" "$SB_LOG" "$XML_LOG"

    # ------------------------------------------------------
    # START IOSTAT
    # ------------------------------------------------------

    echo
    echo "[$(date)] Starting IOSTAT..."

    timeout \
        --signal=INT \
        --kill-after=30s \
        "$TEST_DURATION" \
        iostat -xt "$IOSTAT_INTERVAL" \
        > "$IO_LOG" 2>&1 &

    IO_PID=$!

    echo "IOSTAT PID: $IO_PID"

    # Allow IOSTAT to initialize.

    sleep 3

    # ------------------------------------------------------
    # START SWINGBENCH
    # ------------------------------------------------------

    echo
    echo "[$(date)] Starting Swingbench with $USERS users..."

    echo "Swingbench log : $SB_LOG"
    echo "IOSTAT log     : $IO_LOG"
    echo "XML result     : $XML_LOG"

    timeout \
        --signal=INT \
        --kill-after=30s \
        "$TEST_DURATION" \
        "$CHARBENCH" \
        -c "$CONFIG" \
        -cs "$CONNECT_STRING" \
        -u "$DB_USER" \
        -p "$DB_PASSWORD" \
        -uc "$USERS" \
        -v users,tpm,tps,errs,vresp \
        -r "$XML_LOG" \
        > "$SB_LOG" 2>&1 &

    SB_PID=$!

    echo "Swingbench PID: $SB_PID"

    # ------------------------------------------------------
    # MONITOR SWINGBENCH LOG
    # ------------------------------------------------------

    echo
    echo "Waiting for Swingbench output..."

    TAIL_PID=""

    tail -n 0 -f "$SB_LOG" &
    TAIL_PID=$!

    # ------------------------------------------------------
    # WAIT FOR SWINGBENCH
    # ------------------------------------------------------

    wait "$SB_PID"
    SB_RC=$?

    SB_PID=""

    # Stop live log display.

    kill "$TAIL_PID" 2>/dev/null || true
    wait "$TAIL_PID" 2>/dev/null || true

    TAIL_PID=""

    echo
    echo "Swingbench exit status: $SB_RC"

    # ------------------------------------------------------
    # WAIT FOR IOSTAT
    # ------------------------------------------------------

    echo
    echo "[$(date)] Waiting for IOSTAT collection..."

    wait "$IO_PID"
    IO_RC=$?

    IO_PID=""

    echo "IOSTAT exit status: $IO_RC"

    # ------------------------------------------------------
    # VALIDATE RESULTS
    # ------------------------------------------------------

    echo
    echo "=========================================="
    echo " VALIDATION: $USERS USERS"
    echo "=========================================="

    if [ -s "$SB_LOG" ]; then

        echo "Swingbench log: OK"

        echo "Swingbench lines: $(wc -l < "$SB_LOG")"

    else

        echo "ERROR: Swingbench log is empty."

    fi

    if [ -s "$IO_LOG" ]; then

        echo "IOSTAT log: OK"

        echo "IOSTAT lines: $(wc -l < "$IO_LOG")"

    else

        echo "ERROR: IOSTAT log is empty."

    fi

    if [ -s "$XML_LOG" ]; then

        echo "Swingbench XML: OK"

    else

        echo "WARNING: Swingbench XML missing or empty."

    fi

    # ------------------------------------------------------
    # STOP ON REAL SWINGBENCH FAILURE
    # ------------------------------------------------------

    if [ "$SB_RC" -ne 0 ] && [ "$SB_RC" -ne 124 ]; then

        echo
        echo "ERROR: Swingbench failed at $USERS users."

        echo "Check log: $SB_LOG"

        echo "Stopping remaining tests."

        break

    fi

    # ------------------------------------------------------
    # STOP IF RESULTS ARE EMPTY
    # ------------------------------------------------------

    if [ ! -s "$SB_LOG" ] || [ ! -s "$IO_LOG" ]; then

        echo
        echo "ERROR: Missing test output."
        echo "Stopping remaining tests."

        break

    fi

    echo
    echo "COMPLETED: $USERS CONCURRENT USERS"

    # ------------------------------------------------------
    # COOLING PERIOD
    # ------------------------------------------------------

    if [ "$USERS" -lt "$END_USERS" ]; then

        echo
        echo "Cooling down for 30 seconds..."

        sleep 30

    fi

done

# ----------------------------------------------------------
# FINAL SUMMARY
# ----------------------------------------------------------

END_TIME=$(date +%s)

TOTAL_SECONDS=$((END_TIME - START_TIME))

TOTAL_MINUTES=$((TOTAL_SECONDS / 60))

echo
echo "=================================================="
echo " LONGHORN PERFORMANCE TEST SEQUENCE FINISHED"
echo "=================================================="

echo "Total runtime: ${TOTAL_MINUTES} minutes"

echo
echo "Generated files:"
echo

ls -lh "$RESULT_DIR"

echo
echo "Results directory: $RESULT_DIR"

echo
echo "=================================================="
