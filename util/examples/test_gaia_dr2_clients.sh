#!/usr/bin/env bash
#
# Validation script for lib/gaia_dr2_cone_search.sh against lib/vizquery
# Tests multiple cases with 1, 2, and 3 sources within search radius
# Every case asks the ESA Gaia archive, VizieR and the GAVO Data Center
# (lib/gaia_dr2_cone_search.sh -service=gavo, the last resort of the known-star check in
# util/transients/report_transient.sh)
# Records timing and provides performance summary
#

#################################
# Set the safe locale
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

# Colors for output (disabled if not a terminal)
if [[ -t 1 ]]; then
 RED='\033[0;31m'
 GREEN='\033[0;32m'
 YELLOW='\033[1;33m'
 NC='\033[0m' # No Color
else
 RED=''
 GREEN=''
 YELLOW=''
 NC=''
fi

# Find the VaST root directory
if [[ -f lib/gaia_dr2_cone_search.sh ]]; then
 VASTDIR="$PWD"
elif [[ -f ../../lib/gaia_dr2_cone_search.sh ]]; then
 VASTDIR="$PWD/../.."
else
 echo "ERROR: Cannot find VaST root directory. Run from VaST root or util/examples/" >&2
 exit 1
fi

cd "$VASTDIR" || exit 1

# Find the portable timeout command (timeout on Linux, gtimeout on Mac, lib/timeout as fallback)
TIMEOUT_CMD=$(lib/find_timeout_command.sh)

# Check that required scripts exist
if [[ ! -x lib/gaia_dr2_cone_search.sh ]]; then
 echo "ERROR: lib/gaia_dr2_cone_search.sh not found or not executable" >&2
 exit 1
fi

if [[ ! -x lib/vizquery ]]; then
 echo "ERROR: lib/vizquery not found or not executable" >&2
 exit 1
fi

# Timing arrays
declare -a ESA_TIMES
declare -a VIZIER_TIMES
declare -a GAVO_TIMES
declare -a TEST_NAMES
declare -a TEST_RESULTS

# Test counter
TEST_COUNT=0
PASS_COUNT=0
FAIL_COUNT=0

# lib/gaia_dr2_cone_search.sh exits with code 2 when the TAP service (ESA or GAVO) gave no query
# result (no reply in time, an HTTP 5xx status or a web page instead of the table): a problem of
# the remote service. Any other failure of the client, a source count outside the expected range,
# or ESA and GAVO listing different sources is a client (or catalog) problem. VizieR has no such
# exit code: a VizieR query without the #END# marker counts as no reply. When the ESA health
# check below fails, the ESA queries are not sent at all (ESA_UNAVAILABLE=1).
# Exit codes of this script: 0 - all checks passed; 1 - a client or catalog problem (see above);
# when every failure is a service that gave no query result (an outage): 3 if ESA TAP is among
# them, else 4 if VizieR is, else 5 (GAVO TAP only). For each service that gave no query result
# one line 'GAIA_DR2_SERVICE_UNAVAILABLE ESA', 'GAIA_DR2_SERVICE_UNAVAILABLE VIZIER' or
# 'GAIA_DR2_SERVICE_UNAVAILABLE GAVO' is printed: util/examples/test_vast.sh reports each outage
# under its own code.
ESA_UNAVAILABLE=0
ESA_NO_REPLY_COUNT=0
VIZIER_NO_REPLY_COUNT=0
GAVO_NO_REPLY_COUNT=0
WRONG_COUNT_FAILURES=0
EXIT_CODE_ESA_UNAVAILABLE=3
EXIT_CODE_VIZIER_UNAVAILABLE=4
EXIT_CODE_GAVO_UNAVAILABLE=5

# Function to run a single test
run_test() {
 local test_name="$1"
 local coords="$2"
 local radius="$3"
 local mag_range="$4"
 local expected_min="$5"
 local expected_max="$6"

 TEST_COUNT=$((TEST_COUNT + 1))
 TEST_NAMES+=("$test_name")

 echo ""
 echo "------------------------------------------------------------------------"
 echo "Test $TEST_COUNT: $test_name"
 echo "  Coordinates: $coords"
 echo "  Radius: ${radius}\""
 echo "  Magnitude range: $mag_range"
 echo "  Expected sources: $expected_min - $expected_max"
 echo "------------------------------------------------------------------------"

 # Run ESA TAP query (not when the health check found the service unavailable)
 echo ""
 local esa_start esa_end esa_time esa_output esa_count esa_exit_code
 local esa_asked=0
 local esa_replied=0
 local esa_client_failed=0
 esa_output=""
 esa_count=0
 if [[ "$ESA_UNAVAILABLE" -eq 1 ]]; then
  echo "  [ESA TAP] Not asked: the service failed the health check"
 else
  esa_asked=1
  echo "  [ESA TAP] Querying..."
  esa_start=$(date +%s)
  esa_output=$(lib/gaia_dr2_cone_search.sh -service=esa -out.max=10 -sort=Gmag "$mag_range" "-c=$coords" "-c.rs=$radius" 2>&1)
  esa_exit_code=$?
  esa_end=$(date +%s)
  esa_time=$(echo "$esa_end $esa_start" | awk '{printf "%.3f", $1 - $2}')
  ESA_TIMES+=("$esa_time")

  # Count ESA results: only the source lines the client prints (the output also holds its
  # error messages, see the GAVO count below)
  esa_count=$(echo "$esa_output" | grep -cE '^ [0-9.]+ [0-9]+ ' 2>/dev/null || true)
  # Ensure esa_count is a valid integer
  if ! [[ "$esa_count" =~ ^[0-9]+$ ]]; then
   esa_count=0
  fi

  echo "  [ESA TAP] Time: ${esa_time}s, Sources found: $esa_count"
  if [[ "$esa_exit_code" -eq 2 ]]; then
   ESA_NO_REPLY_COUNT=$((ESA_NO_REPLY_COUNT + 1))
  else
   esa_replied=1
   if [[ "$esa_exit_code" -ne 0 ]] || ! echo "$esa_output" | grep -q "#END#"; then
    # The client failed although ESA did not report a problem: count it as a client failure
    esa_client_failed=1
    WRONG_COUNT_FAILURES=$((WRONG_COUNT_FAILURES + 1))
   fi
  fi
  if [[ -n "$esa_output" ]]; then
   echo "$esa_output" | head -5 | sed 's/^/    /'
   if [[ $(echo "$esa_output" | grep -c "^") -gt 6 ]]; then
    echo "    ..."
   fi
  fi
 fi

 # Run VizieR query
 echo ""
 echo "  [VizieR] Querying..."
 local vizier_start vizier_end vizier_time vizier_output vizier_count
 vizier_start=$(date +%s)
 vizier_output=$($TIMEOUT_CMD 60 lib/vizquery -site=vizier.cds.unistra.fr -mime=text -source=I/345/gaia2 \
  -out.max=10 -out.add=_r -out.form=mini -sort=Gmag "$mag_range" \
  "-c=$coords" "-c.rs=$radius" -out=Source,RA_ICRS,DE_ICRS,Gmag,RPmag,Var 2>/dev/null)
 vizier_end=$(date +%s)
 vizier_time=$(echo "$vizier_end $vizier_start" | awk '{printf "%.3f", $1 - $2}')
 VIZIER_TIMES+=("$vizier_time")

 # Count VizieR results
 vizier_count=$(echo "$vizier_output" | grep -cE "NOT_AVAILABLE|CONSTANT|VARIABLE" 2>/dev/null || true)
 # Ensure vizier_count is a valid integer
 if ! [[ "$vizier_count" =~ ^[0-9]+$ ]]; then
  vizier_count=0
 fi

 echo "  [VizieR] Time: ${vizier_time}s, Sources found: $vizier_count"
 local vizier_replied=1
 if ! echo "$vizier_output" | grep -q "#END#"; then
  vizier_replied=0
  VIZIER_NO_REPLY_COUNT=$((VIZIER_NO_REPLY_COUNT + 1))
 fi
 if [[ -n "$vizier_output" ]]; then
  echo "$vizier_output" | grep -E "NOT_AVAILABLE|CONSTANT|VARIABLE" | head -5 | sed 's/^/    /'
  if [[ $(echo "$vizier_output" | grep -cE "NOT_AVAILABLE|CONSTANT|VARIABLE") -gt 5 ]]; then
   echo "    ..."
  fi
 fi

 # Run GAVO TAP query: the same Gaia DR2 sources as ESA (table gaia.dr2light), but no
 # variability flag - the Var column is always NOT_AVAILABLE
 echo ""
 echo "  [GAVO TAP] Querying..."
 local gavo_start gavo_end gavo_time gavo_output gavo_count gavo_exit_code
 local gavo_replied=0
 local gavo_client_failed=0
 gavo_start=$(date +%s)
 gavo_output=$(lib/gaia_dr2_cone_search.sh -service=gavo -out.max=10 -sort=Gmag "$mag_range" "-c=$coords" "-c.rs=$radius" 2>&1)
 gavo_exit_code=$?
 gavo_end=$(date +%s)
 gavo_time=$(echo "$gavo_end $gavo_start" | awk '{printf "%.3f", $1 - $2}')
 GAVO_TIMES+=("$gavo_time")

 # Count GAVO results: only the source lines the client prints. The output also holds the
 # client's error messages, and GAVO's error document repeats the query with its
 # 'NOT_AVAILABLE' constant, which a count of the Var flags took for a source.
 gavo_count=$(echo "$gavo_output" | grep -cE '^ [0-9.]+ [0-9]+ ' 2>/dev/null || true)
 # Ensure gavo_count is a valid integer
 if ! [[ "$gavo_count" =~ ^[0-9]+$ ]]; then
  gavo_count=0
 fi

 echo "  [GAVO TAP] Time: ${gavo_time}s, Sources found: $gavo_count"
 if [[ "$gavo_exit_code" -eq 2 ]]; then
  GAVO_NO_REPLY_COUNT=$((GAVO_NO_REPLY_COUNT + 1))
 else
  gavo_replied=1
  if [[ "$gavo_exit_code" -ne 0 ]] || ! echo "$gavo_output" | grep -q "#END#"; then
   # The client failed although GAVO did not report a problem: count it as a client failure
   gavo_client_failed=1
   WRONG_COUNT_FAILURES=$((WRONG_COUNT_FAILURES + 1))
  fi
 fi
 if [[ -n "$gavo_output" ]]; then
  echo "$gavo_output" | head -5 | sed 's/^/    /'
  if [[ $(echo "$gavo_output" | grep -c "^") -gt 6 ]]; then
   echo "    ..."
  fi
 fi

 # Validate results
 echo ""
 local test_pass=1

 # Check ESA count is in expected range
 if [[ "$esa_asked" -eq 0 ]]; then
  echo -e "  ${RED}NOT ASKED${NC} ESA TAP failed the health check"
  test_pass=0
 elif [[ "$esa_replied" -eq 0 ]]; then
  echo -e "  ${RED}NO REPLY${NC} ESA TAP returned no query result (client exit code 2 after ${esa_time}s)"
  test_pass=0
 elif [[ "$esa_client_failed" -eq 1 ]]; then
  echo -e "  ${RED}CLIENT FAILURE${NC} lib/gaia_dr2_cone_search.sh exit code $esa_exit_code without an ESA TAP service problem"
  test_pass=0
 elif [[ "$esa_count" -ge "$expected_min" ]] && [[ "$esa_count" -le "$expected_max" ]]; then
  echo -e "  ${GREEN}OK${NC} ESA source count ($esa_count) in expected range [$expected_min-$expected_max]"
 else
  echo -e "  ${RED}WRONG${NC} ESA source count ($esa_count) NOT in expected range [$expected_min-$expected_max]"
  test_pass=0
  WRONG_COUNT_FAILURES=$((WRONG_COUNT_FAILURES + 1))
 fi

 # Check VizieR count is in expected range
 if [[ "$vizier_replied" -eq 0 ]]; then
  echo -e "  ${RED}NO REPLY${NC} VizieR returned no query result (no #END# marker after ${vizier_time}s)"
  test_pass=0
 elif [[ "$vizier_count" -ge "$expected_min" ]] && [[ "$vizier_count" -le "$expected_max" ]]; then
  echo -e "  ${GREEN}OK${NC} VizieR source count ($vizier_count) in expected range [$expected_min-$expected_max]"
 else
  echo -e "  ${RED}WRONG${NC} VizieR source count ($vizier_count) NOT in expected range [$expected_min-$expected_max]"
  test_pass=0
  WRONG_COUNT_FAILURES=$((WRONG_COUNT_FAILURES + 1))
 fi

 # Check GAVO count is in expected range
 if [[ "$gavo_replied" -eq 0 ]]; then
  echo -e "  ${RED}NO REPLY${NC} GAVO TAP returned no query result (client exit code 2 after ${gavo_time}s)"
  test_pass=0
 elif [[ "$gavo_client_failed" -eq 1 ]]; then
  echo -e "  ${RED}CLIENT FAILURE${NC} lib/gaia_dr2_cone_search.sh -service=gavo exit code $gavo_exit_code without a GAVO TAP service problem"
  test_pass=0
 elif [[ "$gavo_count" -ge "$expected_min" ]] && [[ "$gavo_count" -le "$expected_max" ]]; then
  echo -e "  ${GREEN}OK${NC} GAVO source count ($gavo_count) in expected range [$expected_min-$expected_max]"
 else
  echo -e "  ${RED}WRONG${NC} GAVO source count ($gavo_count) NOT in expected range [$expected_min-$expected_max]"
  test_pass=0
  WRONG_COUNT_FAILURES=$((WRONG_COUNT_FAILURES + 1))
 fi

 if [[ "$esa_asked" -eq 1 ]]; then
  # Check counts match between ESA and VizieR
  if [[ "$esa_count" -eq "$vizier_count" ]]; then
   echo -e "  ${GREEN}OK${NC} Source counts match (ESA=$esa_count, VizieR=$vizier_count)"
  else
   echo -e "  ${YELLOW}WARNING${NC} Source counts differ (ESA=$esa_count, VizieR=$vizier_count)"
   # Don't fail on count mismatch - catalogs may have slight differences
  fi

  # Compare source IDs if both returned results
  if [[ "$esa_count" -gt 0 ]] && [[ "$vizier_count" -gt 0 ]]; then
   local esa_first_id vizier_first_id
   esa_first_id=$(echo "$esa_output" | grep -E "NOT_AVAILABLE|CONSTANT|VARIABLE" | head -1 | awk '{print $2}')
   vizier_first_id=$(echo "$vizier_output" | grep -E "NOT_AVAILABLE|CONSTANT|VARIABLE" | head -1 | awk '{print $2}')

   if [[ "$esa_first_id" == "$vizier_first_id" ]]; then
    echo -e "  ${GREEN}OK${NC} First source ID matches: $esa_first_id"
   else
    echo -e "  ${YELLOW}WARNING${NC} First source IDs differ (ESA=$esa_first_id, VizieR=$vizier_first_id)"
   fi
  fi
 fi

 # ESA and GAVO serve the same Gaia DR2 table: when both gave a query result, they must list
 # the same sources. The lists are compared sorted, as the order of stars of equal magnitude
 # is not defined.
 if [[ "$esa_replied" -eq 1 ]] && [[ "$esa_client_failed" -eq 0 ]] && [[ "$gavo_replied" -eq 1 ]] && [[ "$gavo_client_failed" -eq 0 ]]; then
  local esa_ids gavo_ids
  esa_ids=$(echo "$esa_output" | grep -E "NOT_AVAILABLE|CONSTANT|VARIABLE" | awk '{print $2}' | sort | tr '\n' ' ' | sed 's/ $//')
  gavo_ids=$(echo "$gavo_output" | grep -E "NOT_AVAILABLE|CONSTANT|VARIABLE" | awk '{print $2}' | sort | tr '\n' ' ' | sed 's/ $//')
  if [[ "$esa_ids" == "$gavo_ids" ]]; then
   echo -e "  ${GREEN}OK${NC} ESA and GAVO list the same sources: ${esa_ids:-none}"
  else
   echo -e "  ${RED}MISMATCH${NC} ESA and GAVO list different sources (ESA: ${esa_ids:-none}; GAVO: ${gavo_ids:-none})"
   test_pass=0
   WRONG_COUNT_FAILURES=$((WRONG_COUNT_FAILURES + 1))
  fi
 fi

 if [[ "$test_pass" -eq 1 ]]; then
  PASS_COUNT=$((PASS_COUNT + 1))
  TEST_RESULTS+=("PASS")
  echo -e "  ${GREEN}TEST PASSED${NC}"
 else
  FAIL_COUNT=$((FAIL_COUNT + 1))
  TEST_RESULTS+=("FAIL")
  echo -e "  ${RED}TEST FAILED${NC}"
 fi
}

# Function to run parallel stress test
run_parallel_test() {
 echo ""
 echo "------------------------------------------------------------------------"
 echo "Parallel execution test (thread safety)"
 echo "------------------------------------------------------------------------"

 local pids=()
 local tmpdir
 tmpdir=$(mktemp -d 2>/dev/null || echo "/tmp/gaia_test_$$")
 mkdir -p "$tmpdir"

 echo "  Launching 5 parallel ESA queries..."

 # Launch parallel queries with different coordinates
 lib/gaia_dr2_cone_search.sh -out.max=3 -sort=Gmag "Gmag=0.0..14.0" "-c=06:13:37.32 +21:54:26.0" -c.rs=30 > "$tmpdir/esa1.out" 2>&1 &
 pids+=($!)
 lib/gaia_dr2_cone_search.sh -out.max=3 -sort=Gmag "Gmag=0.0..14.0" "-c=12:30:00.00 +12:00:00.0" -c.rs=30 > "$tmpdir/esa2.out" 2>&1 &
 pids+=($!)
 lib/gaia_dr2_cone_search.sh -out.max=3 -sort=Gmag "Gmag=0.0..14.0" "-c=18:00:00.00 -30:00:00.0" -c.rs=30 > "$tmpdir/esa3.out" 2>&1 &
 pids+=($!)
 lib/gaia_dr2_cone_search.sh -out.max=3 -sort=Gmag "Gmag=0.0..14.0" "-c=00:00:00.00 +00:00:00.0" -c.rs=30 > "$tmpdir/esa4.out" 2>&1 &
 pids+=($!)
 lib/gaia_dr2_cone_search.sh -out.max=3 -sort=Gmag "Gmag=0.0..14.0" "-c=06:00:00.00 +23:00:00.0" -c.rs=30 > "$tmpdir/esa5.out" 2>&1 &
 pids+=($!)

 # Wait for all to complete and keep the exit code of each query
 local -a exit_codes
 local i=0
 for pid in "${pids[@]}"; do
  i=$((i + 1))
  wait "$pid"
  exit_codes[i]=$?
 done

 # Check results
 local valid_count=0
 for i in 1 2 3 4 5; do
  if [[ "${exit_codes[$i]}" -eq 0 ]] && grep -q "#END#" "$tmpdir/esa$i.out" 2>/dev/null; then
   valid_count=$((valid_count + 1))
  elif [[ "${exit_codes[$i]}" -eq 2 ]]; then
   ESA_NO_REPLY_COUNT=$((ESA_NO_REPLY_COUNT + 1))
   echo "  query $i got no query result: $(head -n 1 "$tmpdir/esa$i.out" 2>/dev/null)"
  else
   WRONG_COUNT_FAILURES=$((WRONG_COUNT_FAILURES + 1))
   echo "  query $i: client failure (exit code ${exit_codes[$i]}): $(head -n 1 "$tmpdir/esa$i.out" 2>/dev/null)"
  fi
 done

 if [[ "$valid_count" -eq 5 ]]; then
  echo -e "  ${GREEN}OK${NC} All 5 parallel queries completed successfully"
  PASS_COUNT=$((PASS_COUNT + 1))
  TEST_RESULTS+=("PASS")
 else
  echo -e "  ${RED}FAIL${NC} Only $valid_count/5 parallel queries completed"
  FAIL_COUNT=$((FAIL_COUNT + 1))
  TEST_RESULTS+=("FAIL")
 fi

 TEST_COUNT=$((TEST_COUNT + 1))
 TEST_NAMES+=("Parallel execution (5 concurrent)")

 # Cleanup
 rm -rf "$tmpdir"
}

# Print summary
print_summary() {
 echo ""
 echo "+======================================================================+"
 echo "|                           TEST SUMMARY                               |"
 echo "+======================================================================+"

 # Calculate timing statistics
 local esa_total=0 vizier_total=0 gavo_total=0
 local esa_count=${#ESA_TIMES[@]}
 local vizier_count=${#VIZIER_TIMES[@]}
 local gavo_count=${#GAVO_TIMES[@]}

 for t in "${ESA_TIMES[@]}"; do
  esa_total=$(echo "$esa_total $t" | awk '{print $1 + $2}')
 done
 for t in "${VIZIER_TIMES[@]}"; do
  vizier_total=$(echo "$vizier_total $t" | awk '{print $1 + $2}')
 done
 for t in "${GAVO_TIMES[@]}"; do
  gavo_total=$(echo "$gavo_total $t" | awk '{print $1 + $2}')
 done

 # No queries (ESA is not asked when it fails the health check): no average, and no unit after N/A
 local esa_avg vizier_avg gavo_avg
 local esa_avg_text vizier_avg_text gavo_avg_text
 if [[ "$esa_count" -gt 0 ]]; then
  esa_avg=$(echo "$esa_total $esa_count" | awk '{printf "%.3f", $1 / $2}')
  esa_avg_text="${esa_avg}s per query"
 else
  esa_avg="N/A"
  esa_avg_text="N/A"
 fi
 if [[ "$vizier_count" -gt 0 ]]; then
  vizier_avg=$(echo "$vizier_total $vizier_count" | awk '{printf "%.3f", $1 / $2}')
  vizier_avg_text="${vizier_avg}s per query"
 else
  vizier_avg="N/A"
  vizier_avg_text="N/A"
 fi
 if [[ "$gavo_count" -gt 0 ]]; then
  gavo_avg=$(echo "$gavo_total $gavo_count" | awk '{printf "%.3f", $1 / $2}')
  gavo_avg_text="${gavo_avg}s per query"
 else
  gavo_avg="N/A"
  gavo_avg_text="N/A"
 fi

 printf "|  %-66s  |\n" "Tests run: $TEST_COUNT"
 printf "|  %-66s  |\n" "Passed: $PASS_COUNT"
 printf "|  %-66s  |\n" "Failed: $FAIL_COUNT"
 echo "+======================================================================+"
 printf "|  %-66s  |\n" "TIMING STATISTICS"
 echo "+======================================================================+"
 printf "|  %-66s  |\n" "ESA TAP endpoint (gea.esac.esa.int):"
 printf "|    %-64s  |\n" "Total time: ${esa_total}s over $esa_count queries"
 printf "|    %-64s  |\n" "Average time: $esa_avg_text"
 echo "|                                                                      |"
 printf "|  %-66s  |\n" "VizieR CDS endpoint (vizier.cds.unistra.fr):"
 printf "|    %-64s  |\n" "Total time: ${vizier_total}s over $vizier_count queries"
 printf "|    %-64s  |\n" "Average time: $vizier_avg_text"
 echo "|                                                                      |"
 printf "|  %-66s  |\n" "GAVO TAP endpoint (dc.g-vo.org):"
 printf "|    %-64s  |\n" "Total time: ${gavo_total}s over $gavo_count queries"
 printf "|    %-64s  |\n" "Average time: $gavo_avg_text"
 echo "+======================================================================+"

 # Speed comparison
 if [[ "$esa_avg" != "N/A" ]] && [[ "$vizier_avg" != "N/A" ]]; then
  local speedup
  speedup=$(echo "$vizier_avg $esa_avg" | awk '{if ($2 > 0) printf "%.2f", $1 / $2; else print "N/A"}')
  # The flag is set before the print: an awk may read 'print (c) ? 1 : 0' as 'print (list)'
  if [[ $(echo "$esa_avg $vizier_avg" | awk '{faster = 0; if ($1 < $2) faster = 1; print faster}') -eq 1 ]]; then
   printf "|  %-66s  |\n" "ESA is ${speedup}x faster than VizieR on average"
  else
   speedup=$(echo "$esa_avg $vizier_avg" | awk '{if ($2 > 0) printf "%.2f", $1 / $2; else print "N/A"}')
   printf "|  %-66s  |\n" "VizieR is ${speedup}x faster than ESA on average"
  fi
 fi

 echo "+======================================================================+"

 # Final result
 echo ""
 if [[ "$FAIL_COUNT" -eq 0 ]]; then
  echo -e "${GREEN}All tests passed!${NC}"
  return 0
 else
  echo -e "${RED}Some tests failed!${NC}"
  return 1
 fi
}

# Main test execution
echo "+======================================================================+"
echo "|     Gaia DR2 Client Validation: ESA TAP and GAVO TAP vs VizieR       |"
echo "|     Testing lib/gaia_dr2_cone_search.sh against lib/vizquery         |"
echo "+======================================================================+"
echo ""
echo "Starting tests at $(date)"

# ESA TAP health check: one minimal query with a short time limit, sent with curl directly and
# not through lib/gaia_dr2_cone_search.sh, so a broken client cannot pass for an ESA outage.
# If ESA does not answer it, the ESA queries below would only spend 10 x 90 s + 90 s waiting:
# they are not sent, and VizieR and GAVO are still tested. The reply must be the CSV table, not
# only HTTP status 200: from 2026-11-25 the archive answered every request with its 1.5 MB
# 'preparations for DR4' web page and HTTP status 200, which passed a status-only check
# (--max-filesize refuses that page at once, with curl exit code 63).
echo ""
echo "ESA TAP health check (SELECT TOP 1, 30 s time limit)..."
esa_check_reply=$(curl -s --max-time 30 --max-filesize 1000000 -w '\n%{http_code}' "https://gea.esac.esa.int/tap-server/tap/sync" -d "REQUEST=doQuery" -d "LANG=ADQL" -d "FORMAT=csv" --data-urlencode "QUERY=SELECT TOP 1 source_id FROM gaiadr2.gaia_source" 2>/dev/null)
esa_check_curl_exit_code=$?
esa_check_reply=$(echo "$esa_check_reply" | tr -d '\r')
esa_check_status=$(echo "$esa_check_reply" | tail -n 1)
esa_check_first_line=$(echo "$esa_check_reply" | sed '$d' | head -n 1)
if [[ "$esa_check_curl_exit_code" -ne 0 ]] || [[ "$esa_check_status" != "200" ]] || [[ "$esa_check_first_line" != *source_id* ]]; then
 ESA_UNAVAILABLE=1
 echo "ESA TAP returned no query result (curl exit code $esa_check_curl_exit_code, HTTP status $esa_check_status, first line of the reply: '$(echo "$esa_check_first_line" | cut -c1-80)')."
 echo "The ESA TAP service is unavailable - skipping the ESA TAP queries, VizieR and GAVO TAP are still tested."
else
 echo "ESA TAP replied."
fi

# Test cases with different expected source counts
# Format: run_test "name" "coords" "radius_arcsec" "mag_range" "min_expected" "max_expected"

# Single source tests (small radius around known bright star)
run_test "Single source - tight radius" \
 "06:13:37.32 +21:54:26.0" "5" "Gmag=0.0..14.0" 1 1

# Two sources test (medium radius)
run_test "Two sources - medium radius" \
 "06:13:37.32 +21:54:26.0" "20" "Gmag=0.0..14.0" 1 3

# Three or more sources test (larger radius)
run_test "Multiple sources - larger radius" \
 "06:13:37.32 +21:54:26.0" "60" "Gmag=0.0..16.0" 3 10

# Dense field test (galactic plane region)
run_test "Dense field - galactic plane" \
 "18:00:00.00 -30:00:00.0" "30" "Gmag=0.0..15.0" 1 10

# Sparse field test (high galactic latitude)
run_test "Sparse field - high latitude" \
 "12:00:00.00 +80:00:00.0" "60" "Gmag=0.0..16.0" 0 5

# Variable star test
run_test "Known variable region" \
 "06:25:00.65 +24:55:22.5" "15" "Gmag=0.0..14.0" 1 3

# Faint magnitude test
run_test "Faint sources" \
 "06:13:37.32 +21:54:26.0" "60" "Gmag=14.0..17.0" 1 10

# Bright magnitude test
run_test "Bright sources only" \
 "06:13:37.32 +21:54:26.0" "120" "Gmag=0.0..12.0" 1 5

# Magnitude range in the RP band, as util/transients/report_transient.sh passes it for
# TICA TESS (GAIA_BAND_FOR_CATALOGED_SOURCE_CHECK=RPmag). A client that drops the RPmag
# range returns all 10 requested stars here.
run_test "Bright sources only - RP band" \
 "06:13:37.32 +21:54:26.0" "120" "RPmag=0.0..12.0" 1 3

# Zero result test (very tight constraints)
run_test "No sources expected" \
 "06:13:37.32 +21:54:26.0" "1" "Gmag=0.0..8.0" 0 0

# Run parallel execution test (ESA TAP only)
if [[ "$ESA_UNAVAILABLE" -eq 1 ]]; then
 echo ""
 echo "Parallel execution test (thread safety) not performed: the ESA TAP service failed the health check"
else
 run_parallel_test
fi

# Print summary
print_summary
exit_code=$?

# Exit codes: see the note at the top. Every service that gave no query result gets its own
# 'GAIA_DR2_SERVICE_UNAVAILABLE' line, also when a client problem fails the test anyway.
if [[ "$ESA_UNAVAILABLE" -eq 1 ]]; then
 echo "ESA TAP failed the health check - its queries were not sent"
 echo "GAIA_DR2_SERVICE_UNAVAILABLE ESA"
elif [[ "$ESA_NO_REPLY_COUNT" -gt 0 ]]; then
 echo "ESA TAP gave no query result for $ESA_NO_REPLY_COUNT queries"
 echo "GAIA_DR2_SERVICE_UNAVAILABLE ESA"
fi
if [[ "$VIZIER_NO_REPLY_COUNT" -gt 0 ]]; then
 echo "VizieR gave no query result for $VIZIER_NO_REPLY_COUNT queries"
 echo "GAIA_DR2_SERVICE_UNAVAILABLE VIZIER"
fi
if [[ "$GAVO_NO_REPLY_COUNT" -gt 0 ]]; then
 echo "GAVO TAP gave no query result for $GAVO_NO_REPLY_COUNT queries"
 echo "GAIA_DR2_SERVICE_UNAVAILABLE GAVO"
fi
if [[ "$WRONG_COUNT_FAILURES" -gt 0 ]]; then
 echo "$WRONG_COUNT_FAILURES client failures, wrong source counts or ESA/GAVO mismatches - reporting a client problem"
 exit_code=1
elif [[ "$ESA_UNAVAILABLE" -eq 1 ]] || [[ "$ESA_NO_REPLY_COUNT" -gt 0 ]]; then
 echo "Every failure is a service outage - reporting the ESA TAP outage"
 exit_code=$EXIT_CODE_ESA_UNAVAILABLE
elif [[ "$VIZIER_NO_REPLY_COUNT" -gt 0 ]]; then
 echo "Every failure is a service outage - reporting the VizieR outage"
 exit_code=$EXIT_CODE_VIZIER_UNAVAILABLE
elif [[ "$GAVO_NO_REPLY_COUNT" -gt 0 ]]; then
 echo "Every failure is a service outage - reporting the GAVO TAP outage"
 exit_code=$EXIT_CODE_GAVO_UNAVAILABLE
fi

echo ""
echo "Tests completed at $(date)"
exit $exit_code
