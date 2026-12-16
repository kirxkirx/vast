#!/usr/bin/env bash

# This script will update the copies of VSX and ASASSN-V catalogs for offline use

# Max total time for catalog download
# Assume the connection is fast enough for the catalog to be downlaoded in less than
CATALOG_DOWNLOAD_TIMEOUT_SEC=3600

# Temporary-failure tolerance: how many times to (re)start each download
# command and how long to wait between the attempts. The curl commands use
# '--continue-at -', so every retry RESUMES the partial file left by the
# previous attempt instead of starting from zero - on an unstable connection
# a large transfer (astorb.dat.gz is >100 MB) then completes incrementally
# across the attempts even when no single attempt can pull the whole file.
# An attempt that delivers nothing at all ends the attempts on that source at
# once and the next source is tried (see attempt_download_with_resume()).
# Both values are env-overridable for hosts with especially flaky links.
# Every download gives up on a transfer slower than 1000 bytes/s for 30 s
# (--speed-limit 1000 --speed-time 30). The floor used to be 100 bytes/s, at which
# a 370 MB catalog would take six weeks: a source that trickles that slowly is as
# good as down, and the next source should be asked instead.
: "${CATALOG_DOWNLOAD_ATTEMPTS:=3}"
: "${CATALOG_DOWNLOAD_RETRY_DELAY_SEC:=60}"

# How long a failed download is remembered before the catalog is attempted
# again. This is not an optimisation, it is what stops a source that is
# permanently broken from being re-fetched thousands of times in one run.
#
# lib/catalogs/check_catalogs_offline runs this script, and it is itself run
# once per transient candidate. While a catalog cannot be obtained - a mirror
# serving a truncated file, an upstream that is down - every single candidate
# pays for a fresh download and a fresh rejection. On 2026-09-14 that turned
# the artificial-star test into a three-hour hang that consumed the entire
# 300-minute GitHub Actions budget: the ASAS-SN mirror was serving a
# 643888-byte stub, the size floor correctly refused it every time, and
# nothing remembered that it had just been refused. A no-op run of this script
# costs 0.06 s; one that re-downloads and re-rejects costs about 2 s.
#
# A failure is therefore recorded next to the catalog it belongs to and the
# download is skipped until the marker ages out. "force" ignores and clears the
# markers, so a mirror that has just been repaired can be picked up at once.
: "${CATALOG_DOWNLOAD_FAILURE_COOLDOWN_SEC:=3600}"

# Name of the marker recording that this catalog could not be downloaded.
catalog_download_failure_marker_name() {
 echo "$1.download_failed"
}

# 0 (true) when this catalog failed to download recently enough that we should
# not try again yet.
recent_catalog_download_failure() {
 RECENT_FAILURE_MARKER=`catalog_download_failure_marker_name "$1"`
 if [ ! -f "$RECENT_FAILURE_MARKER" ];then
  return 1
 fi
 # GNU stat then BSD stat, the same pattern used elsewhere in this script.
 RECENT_FAILURE_MARKER_UNIXSEC=`stat -c "%Y" "$RECENT_FAILURE_MARKER" 2>/dev/null`
 if [ -z "$RECENT_FAILURE_MARKER_UNIXSEC" ];then
  RECENT_FAILURE_MARKER_UNIXSEC=`stat -f "%m" "$RECENT_FAILURE_MARKER" 2>/dev/null`
 fi
 if [ -z "$RECENT_FAILURE_MARKER_UNIXSEC" ];then
  # The marker is there but we cannot read its age: treat it as fresh rather
  # than fall back into the retry storm it exists to prevent.
  return 0
 fi
 RECENT_FAILURE_AGE_SEC=$(( `date +%s` - RECENT_FAILURE_MARKER_UNIXSEC ))
 if [ "$RECENT_FAILURE_AGE_SEC" -lt 0 ] 2>/dev/null ;then
  # Clock went backwards; do not trust the marker.
  return 1
 fi
 if [ "$RECENT_FAILURE_AGE_SEC" -lt "$CATALOG_DOWNLOAD_FAILURE_COOLDOWN_SEC" ] 2>/dev/null ;then
  return 0
 fi
 return 1
}

remember_catalog_download_failure() {
 REMEMBER_FAILURE_MARKER=`catalog_download_failure_marker_name "$1"`
 : > "$REMEMBER_FAILURE_MARKER" 2>/dev/null
}

forget_catalog_download_failure() {
 FORGET_FAILURE_MARKER=`catalog_download_failure_marker_name "$1"`
 rm -f "$FORGET_FAILURE_MARKER"
}

# Run a download command up to CATALOG_DOWNLOAD_ATTEMPTS times, resuming the
# partial output file between the attempts. For .gz targets the completed
# file must also pass a gzip integrity test: a resumed download stitched
# from two different versions of the remote file (the mirror may have
# regenerated it between attempts or between script runs) produces a corrupt
# archive, which is discarded so the next attempt starts from scratch.
# $1 - the full download command
# $2 - the output file that command writes
# Size of a file in bytes, GNU stat then BSD stat; empty if neither works.
get_file_size_in_bytes() {
 # -L makes stat follow a symbolic link and report the size of the file it
 # points to. This matters because a catalog is often a symlink: unmw links
 # astorb.dat in every per-field working copy to the one in the reference VaST
 # copy. Without -L stat reports the length of the link path itself (e.g. 24 bytes
 # for /var/www/vast/astorb.dat), the catalog looks hopelessly incomplete, and
 # every field run re-downloads the whole asteroid database over the link.
 FILE_SIZE_IN_BYTES=`stat -L -c '%s' "$1" 2>/dev/null`
 if [ -z "$FILE_SIZE_IN_BYTES" ];then
  FILE_SIZE_IN_BYTES=`stat -L -f '%z' "$1" 2>/dev/null`
 fi
 echo "$FILE_SIZE_IN_BYTES"
}

# The size a remote file advertises, or empty when the server sends no
# Content-Length (the live ASAS-SN endpoint streams the CSV without one).
get_remote_content_length() {
 curl $VAST_CURL_PROXY --connect-timeout 10 --max-time 60 --insecure --silent --head --location "$1" 2>/dev/null | grep -i '^content-length:' | tail -n1 | awk '{print $2}' | tr -d '\r\n'
}

# The smallest size we are ever willing to accept for a catalog, in bytes.
# This is the ONLY check that catches a well-formed but drastically incomplete
# catalog on a FRESH install, where there is no previous local file for the
# shrink check below to compare against. That is not hypothetical: in Sep 2026
# the kirx.net mirror served an asassnv.csv of 643888 bytes - a perfectly valid
# CSV with the right header, 79 fields per line and a complete final line, but
# only 1000 of the ~687000 records, i.e. one unpaginated page from the ASAS-SN
# web endpoint. Hosts that already had a good catalog were saved by the shrink
# check; ariel, which did not, installed the stub and its variable-star
# identification silently degraded.
# The floors are deliberately FAR below the real sizes (asassnv.csv ~443 MB,
# vsx.dat ~370 MB, astorb.dat ~110 MB, ObsCodes.html ~145 kB) so that a genuine
# new release can shrink a lot without tripping them.
get_catalog_minimum_expected_size_in_bytes() {
 case "$1" in
  *asassnv.csv)
   echo 100000000
   ;;
  *vsx.dat)
   echo 100000000
   ;;
  *astorb.dat)
   echo 30000000
   ;;
  *ObsCodes.html)
   echo 50000
   ;;
  *)
   echo 0
   ;;
 esac
}

# Structural check for a downloaded catalog: does the file end where a complete
# file is supposed to end? Catches a download cut off in the middle of a record.
# It does NOT catch a cut at a record boundary - that is what the size checks are
# for.
#
# There is no single rule that works for all four catalogs, because they have
# nothing in common beyond being text. Each one gets the test that matches what
# is actually invariant about it:
#
#  astorb.dat, vsx.dat  fixed-width records - every line is exactly the same
#                       length (267 and 205 characters), so a short final line
#                       means a cut mid-record. Except that the vsx.dat OID
#                       field is 7 characters wide and an OID of 10000000 or
#                       more pushes the rest of its record one character to
#                       the right (556968 of the 10300760 records in Dec
#                       2026, see vsx_record_column_shift() in
#                       src/catalogs/check_catalogs_offline.c), so the length
#                       check discounts that. Their whitespace FIELD count is
#                       not constant, because object names hold a variable
#                       number of words ("1 Ceres" against "6331 P-L"), so
#                       counting fields would reject perfectly good files.
#  asassnv.csv          variable-length records, but exactly 79 comma-separated
#                       fields on every line.
#  ObsCodes.html        an HTML page, not a record file: the codes live inside
#                       <pre>...</pre> and the observatory name is an unpadded
#                       last column, so neither the line length nor the field
#                       count is constant. The only reliable end-of-file marker
#                       is the closing tag. Counting fields here rejected every
#                       single download - the last line "</pre>" has one field
#                       and the line above it has four - which broke catalog
#                       installation on every machine without a local copy.
#
# A format this function does not know gets no structural check at all: a check
# that misunderstands the format is worse than no check, because it refuses good
# data forever rather than only on a bad day.
#
# $1 is the file to inspect (usually the freshly downloaded temporary copy);
# $2 is the name of the catalog it will become, which selects the test.
verify_catalog_structure() {
 VERIFY_CATALOG_FILE="$1"
 VERIFY_CATALOG_NAME="$2"
 if [ -z "$VERIFY_CATALOG_NAME" ];then
  VERIFY_CATALOG_NAME="$1"
 fi
 if [ ! -s "$VERIFY_CATALOG_FILE" ];then
  return 1
 fi
 # A file not ending in a newline was cut mid-record - true of every format here
 # except the ASAS-SN CSV export, which the PUBLISHER itself ends in the middle of
 # a record: the 443578365-byte catalog stops 351 bytes into a partial 41-of-79-field
 # line with no final newline. That is a property of the source, not evidence of a
 # broken transfer, and refusing it made the complete catalog uninstallable on every
 # host - the strict rule rejected the only good copy in existence. For *.csv the
 # completeness of the transfer is already established by the Content-Length check in
 # the caller, so here we only note the unterminated last line and let the field-count
 # test below run on the last two COMPLETE records.
 VERIFY_CATALOG_UNTERMINATED_LAST_LINE=0
 if [ -n "`tail -c 1 \"$VERIFY_CATALOG_FILE\" 2>/dev/null`" ];then
  case "$VERIFY_CATALOG_NAME" in
   *.csv)
    VERIFY_CATALOG_UNTERMINATED_LAST_LINE=1
    echo "NOTE: $VERIFY_CATALOG_FILE does not end with a newline - ignoring its incomplete last record, as the ASAS-SN export is published that way" >&2
    ;;
   *)
    echo "WARNING: $VERIFY_CATALOG_FILE does not end with a newline - it looks cut off in the middle of a record" >&2
    return 1
    ;;
  esac
 fi
 case "$VERIFY_CATALOG_NAME" in
  *ObsCodes.html*)
   # tr -d '\r' so a CRLF-served copy is not mistaken for a truncated one.
   VERIFY_CATALOG_LAST_LINE=`awk 'NF>0 {last_line=$0} END {print last_line}' "$VERIFY_CATALOG_FILE" 2>/dev/null | tr -d '\r'`
   if [ "$VERIFY_CATALOG_LAST_LINE" != "</pre>" ];then
    echo "WARNING: $VERIFY_CATALOG_FILE does not end with the </pre> tag that closes the MPC observatory-code list (its last non-empty line is '$VERIFY_CATALOG_LAST_LINE') - it looks incomplete" >&2
    return 1
   fi
   ;;
  *.csv)
   # Files with fewer than two lines are skipped. When the final record is
   # unterminated it is the publisher's own partial line, so compare the two
   # COMPLETE records before it instead - a transfer that really was cut mid-record
   # still trips this, because it almost never lands exactly on a record boundary.
   if [ $VERIFY_CATALOG_UNTERMINATED_LAST_LINE -eq 1 ];then
    VERIFY_CATALOG_LAST_TWO_LINES=`tail -n 3 "$VERIFY_CATALOG_FILE" 2>/dev/null | head -n 2`
   else
    VERIFY_CATALOG_LAST_TWO_LINES=`tail -n 2 "$VERIFY_CATALOG_FILE" 2>/dev/null`
   fi
   if ! echo "$VERIFY_CATALOG_LAST_TWO_LINES" | awk -F',' 'NR==1{first=NF} NR==2{second=NF} END{if (NR<2) exit 0; exit !(first==second)}' ;then
    echo "WARNING: the last line of $VERIFY_CATALOG_FILE has a different number of comma-separated fields than the line before it - it looks cut off in the middle of a record" >&2
    return 1
   fi
   ;;
  *vsx.dat*)
   # A record whose OID has 8 digits is one character longer (see above), so
   # leave out the digits of the OID that reach past byte 7 before comparing.
   if ! tail -n 2 "$VERIFY_CATALOG_FILE" 2>/dev/null | awk '{n=length($0); if (match($0, /^ *[0-9]+ /) && RLENGTH > 8) n-=RLENGTH-8} NR==1{first=n} NR==2{second=n} END{if (NR<2) exit 0; exit !(first==second)}' ;then
    echo "WARNING: the last line of $VERIFY_CATALOG_FILE is not the same length as the line before it - this is a fixed-width catalog, so it looks cut off in the middle of a record" >&2
    return 1
   fi
   ;;
  *astorb*)
   if ! tail -n 2 "$VERIFY_CATALOG_FILE" 2>/dev/null | awk 'NR==1{first=length($0)} NR==2{second=length($0)} END{if (NR<2) exit 0; exit !(first==second)}' ;then
    echo "WARNING: the last line of $VERIFY_CATALOG_FILE is not the same length as the line before it - this is a fixed-width catalog, so it looks cut off in the middle of a record" >&2
    return 1
   fi
   ;;
  *)
   # Unknown format: no structural check rather than a wrong one.
   ;;
 esac
 return 0
}

# How many records of a Bright Star Catalogue copy (CDS V/50 layout) carry a well-formed
# J2000 position in bytes 76-90, the only part of the catalog VaST reads (see the list
# extraction near the end of this script). The complete catalog has 9110 records, 9096 of
# them with a position; an HTML error page or a stub has next to none. The lines are of
# varying length (trailing blanks are trimmed), so a line-length test would not work here.
# Prints 0 for a missing or empty file.
count_bright_star_catalog_records_with_coordinates() {
 if [ ! -s "$1" ];then
  echo 0
  return 0
 fi
 awk 'substr($0,76,15) ~ /^[0-9][0-9][0-9][0-9][0-9][0-9][.][0-9][-+][0-9][0-9][0-9][0-9][0-9][0-9]$/ {n++} END {print n+0}' "$1"
}

# The ASAS-SN V-band catalog comes in two layouts. VaST reads the 79-column one
# ("source_id,asassn_name,other_names,raj2000,dej2000,..."). The "Full Dataset" that
# https://asas-sn.osu.edu/variables links to (asassn_catalog_full.csv on Google Drive,
# 2022-03-22, 687695 records) has three more database columns - id first, then
# created_at and updated_at - and check_catalogs_offline, which recognises the layout
# by the first header field, silently finds nothing at all in it. The same export also
# pads other_names with spaces in ~900 records and writes some numbers as binary-float
# noise (period 490.58233330000013 for 490.5823333) that VaST would print verbatim.
#
# Rewrite a file in the database layout into the 79-column one in place; leave any
# other file untouched. Columns are dropped by NAME, so a reordered dump cannot be cut
# in the wrong places. The float cleanup only touches values that are a plain decimal
# number ending in a run of 0000 or 9999 plus one or two stray digits, which %.15g
# turns back into the intended number. It must be anchored to the whole value: names
# such as "TAOS 160.00004" in other_names end the same way and an unanchored pattern
# turns them into "0". Returns non-zero if the file needed converting and the
# conversion failed.
normalise_asassnv_catalog_layout() {
 NORMALISE_ASASSNV_FILE="$1"
 if ! head -n 1 "$NORMALISE_ASASSNV_FILE" 2>/dev/null | grep -q '^id,source_id,asassn_name,other_names,raj2000,dej2000,' ;then
  return 0
 fi
 echo "Converting $NORMALISE_ASASSNV_FILE from the ASAS-SN database layout (id,...,created_at,updated_at,...) to the 79-column layout VaST reads" >&2
 if ! awk -F',' '
  NR == 1 {
   for (i= 1; i <= NF; i++) {
    if ( $i == "id" || $i == "created_at" || $i == "updated_at" ) drop[i]= 1
    if ( $i == "other_names" ) other_names_column= i
   }
  }
  {
   n= 0
   line= ""
   for (i= 1; i <= NF; i++) {
    if ( i in drop ) continue
    v= $i
    if ( i == other_names_column ) gsub(/^ +| +$/, "", v)
    else if ( NR > 1 && v ~ /^-?[0-9]+\.[0-9]*(0000|9999)[0-9]?[0-9]$/ ) v= sprintf("%.15g", v)
    line= ( n++ ? line "," v : v )
   }
   print line
  }' "$NORMALISE_ASASSNV_FILE" > "$NORMALISE_ASASSNV_FILE.converting" ;then
  rm -f "$NORMALISE_ASASSNV_FILE.converting"
  return 1
 fi
 if ! head -n 1 "$NORMALISE_ASASSNV_FILE.converting" | grep -q '^source_id,asassn_name,other_names,raj2000,dej2000,' ;then
  echo "${CATALOG_FAILURE_LEVEL:-ERROR}: converting $NORMALISE_ASASSNV_FILE did not produce the expected header" >&2
  rm -f "$NORMALISE_ASASSNV_FILE.converting"
  return 1
 fi
 mv -f "$NORMALISE_ASASSNV_FILE.converting" "$NORMALISE_ASASSNV_FILE"
}

# One catalog that cannot be updated must not stop the other three from being
# updated. ObsCodes.html is first in the update loop, so before this any failure
# on it - an MPC outage, a mirror hiccup, a bug in one of the checks above -
# also blocked astorb.dat, vsx.dat and asassnv.csv, which is how a single wrong
# structural test could leave a machine with no catalogs at all.
#
# The severity depends on what is already on disk. Failing to REFRESH a catalog
# we already hold is a warning; failing to OBTAIN one we do not hold is an
# error that the exit code must report, but even then the remaining catalogs are
# still attempted first. Call it and then `continue` to the next catalog.
CATALOG_UPDATE_HARD_FAILURE=0
note_catalog_update_failure() {
 NOTE_CATALOG_NAME="$1"
 # Remember the failure whatever its severity, so the next caller does not
 # repeat a download that has just been shown not to work.
 remember_catalog_download_failure "$NOTE_CATALOG_NAME"
 if [ "$CATALOG_IS_OPTIONAL" -eq 1 ] 2>/dev/null ;then
  echo "WARNING: the optional catalog $NOTE_CATALOG_NAME could not be updated - continuing without updating it" >&2
  return 0
 fi
 if [ -s "$NOTE_CATALOG_NAME" ];then
  # Only an installed copy that is plausibly complete is worth keeping: a stub
  # left in place would degrade every run from now on, exactly as the 1000-record
  # asassnv.csv did on ariel.
  NOTE_INSTALLED_SIZE_BYTES=`get_file_size_in_bytes "$NOTE_CATALOG_NAME"`
  NOTE_MINIMUM_SIZE_BYTES=`get_catalog_minimum_expected_size_in_bytes "$NOTE_CATALOG_NAME"`
  if [ -z "$NOTE_INSTALLED_SIZE_BYTES" ] || [ "$NOTE_MINIMUM_SIZE_BYTES" -le 0 ] 2>/dev/null || [ "$NOTE_INSTALLED_SIZE_BYTES" -ge "$NOTE_MINIMUM_SIZE_BYTES" ] 2>/dev/null ;then
   echo "WARNING: $NOTE_CATALOG_NAME could not be updated - keeping the copy that is already installed and carrying on with the other catalogs" >&2
   return 0
  fi
  echo "ERROR: $NOTE_CATALOG_NAME could not be updated and the copy on disk is too small to be usable" >&2
 else
  echo "ERROR: $NOTE_CATALOG_NAME could not be updated and there is no copy installed" >&2
 fi
 CATALOG_UPDATE_HARD_FAILURE=1
 return 0
}

attempt_download_with_resume() {
 DOWNLOAD_ATTEMPT_COUNTER=1
 while true ;do
  DOWNLOAD_SIZE_BEFORE_ATTEMPT=$(get_file_size_in_bytes "$2")
  $1
  DOWNLOAD_EXIT_CODE=$?
  if [ $DOWNLOAD_EXIT_CODE -eq 0 ];then
   case "$2" in
    *.gz)
     if gzip -t "$2" 2>/dev/null ;then
      return 0
     fi
     echo "WARNING: $2 fails the gzip integrity test - discarding it, the next attempt will re-download from scratch" >&2
     rm -f "$2"
     ;;
    *)
     return 0
     ;;
   esac
  else
   echo "WARNING: download attempt $DOWNLOAD_ATTEMPT_COUNTER of $CATALOG_DOWNLOAD_ATTEMPTS failed with curl exit code $DOWNLOAD_EXIT_CODE" >&2
   # The attempts are for a transfer that breaks off half-way: the next one
   # resumes it. An attempt that did not add a single byte - the source cannot
   # be resolved or connected to, or it stalls before sending anything, and that
   # after curl's own retry - means the source is down, and asking it again a
   # minute later only holds up the next source. When scan.sai.msu.ru dropped
   # every connection from a GitHub Actions runner on 2026-11-29, each catalog
   # that tried it first lost 4.7 minutes here before its fallback was tried.
   DOWNLOAD_SIZE_AFTER_ATTEMPT=$(get_file_size_in_bytes "$2")
   if [ "$DOWNLOAD_SIZE_AFTER_ATTEMPT" = "$DOWNLOAD_SIZE_BEFORE_ATTEMPT" ];then
    echo "WARNING: the source delivered nothing - not retrying it, the next source is tried instead" >&2
    return 1
   fi
  fi
  if [ "$DOWNLOAD_ATTEMPT_COUNTER" -ge "$CATALOG_DOWNLOAD_ATTEMPTS" ];then
   return 1
  fi
  DOWNLOAD_ATTEMPT_COUNTER=$((DOWNLOAD_ATTEMPT_COUNTER+1))
  echo "Waiting $CATALOG_DOWNLOAD_RETRY_DELAY_SEC seconds before download attempt $DOWNLOAD_ATTEMPT_COUNTER (a partial file, if any, will be resumed)" >&2
  sleep "$CATALOG_DOWNLOAD_RETRY_DELAY_SEC"
 done
}

# Download a catalog from one source - but ask the source first how big the file it
# is offering is, and skip it without downloading if that is below the floor for
# this catalog. A source serving a well-formed but drastically incomplete file
# downloads with curl exit code 0, and the validation gates in the main loop then
# reject the file and 'continue' to the next CATALOG, never to the next source - so
# the stub has to be recognised here, before the download, for the next source to
# get its turn. That is how one poisoned mirror took the ASAS-SN catalog away from
# every non-RU host in Sep 2026: the 100 MB floor detected the 643888-byte stub
# perfectly well, but nothing could route around it.
#
# The HEAD request costs ~0.3 s. It fails OPEN: a server that sends no
# Content-Length leaves the size empty and the source is attempted anyway, as is a
# catalog whose floor is 0.
# $1 - the download command; its last word is the URL
# $2 - the file that command writes
# $3 - the catalog it will become (selects the floor)
# Sets DOWNLOAD_URL_USED to the URL, which the size check in the main loop compares
# the downloaded file against. Returns 0 if the download succeeded.
download_catalog_from_source() {
 DOWNLOAD_URL_USED=`echo "$1" | awk '{print $NF}' | tr -d '"'`
 SOURCE_ADVERTISED_SIZE_BYTES=`get_remote_content_length "$DOWNLOAD_URL_USED"`
 SOURCE_MINIMUM_SIZE_BYTES=`get_catalog_minimum_expected_size_in_bytes "$3"`
 if [ -n "$SOURCE_ADVERTISED_SIZE_BYTES" ] && [ "$SOURCE_MINIMUM_SIZE_BYTES" -gt 0 ] 2>/dev/null && [ "$SOURCE_ADVERTISED_SIZE_BYTES" -lt "$SOURCE_MINIMUM_SIZE_BYTES" ] 2>/dev/null ;then
  echo "WARNING: $DOWNLOAD_URL_USED advertises only $SOURCE_ADVERTISED_SIZE_BYTES bytes for $3 ($SOURCE_MINIMUM_SIZE_BYTES expected at least) - it is serving an incomplete catalog, skipping this source" >&2
  return 1
 fi
 echo "### download command ###
$PWD" >&2
 echo "$1" >&2
 if ! attempt_download_with_resume "$1" "$2" ;then
  return 1
 fi
 # The HEAD check above cannot see everything: a missing file on a web server
 # typically comes back as a short HTML error page with no Content-Length, and curl
 # (without --fail) reports that as a successful download. The validation gates in
 # the main loop would reject it, but only by giving up on the whole catalog, so
 # apply the size floor here, where rejecting the file still lets the next source
 # have a go. Compressed downloads are exempt: the floor is for the unpacked
 # catalog, and an error page never passes the gzip test in
 # attempt_download_with_resume() anyway.
 case "$2" in
  *.gz)
   ;;
  *)
   SOURCE_DOWNLOADED_SIZE_BYTES=`get_file_size_in_bytes "$2"`
   if [ -n "$SOURCE_DOWNLOADED_SIZE_BYTES" ] && [ "$SOURCE_MINIMUM_SIZE_BYTES" -gt 0 ] 2>/dev/null && [ "$SOURCE_DOWNLOADED_SIZE_BYTES" -lt "$SOURCE_MINIMUM_SIZE_BYTES" ] 2>/dev/null ;then
    echo "WARNING: $DOWNLOAD_URL_USED delivered only $SOURCE_DOWNLOADED_SIZE_BYTES bytes for $3 ($SOURCE_MINIMUM_SIZE_BYTES expected at least) - an error page or an incomplete catalog, trying the next source" >&2
    rm -f "$2"
    return 1
   fi
   ;;
 esac
 return 0
}

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

#################################
# Determine the VaST root directory from this script's own location and cd into
# it, so the script works regardless of the directory it is launched from (e.g.
# an /etc/crontab entry that calls it by absolute path without cd-ing first).
# Everything below refers to the catalog files by paths relative to the VaST root.

# A more portable realpath wrapper
function vastrealpath {
  # On Linux, just go for the fastest option which is 'readlink -f'
  REALPATH=`readlink -f "$1" 2>/dev/null`
  if [ $? -ne 0 ];then
   # If we are on Mac OS X system, GNU readlink might be installed as 'greadlink'
   REALPATH=`greadlink -f "$1" 2>/dev/null`
   if [ $? -ne 0 ];then
    REALPATH=`realpath "$1" 2>/dev/null`
    if [ $? -ne 0 ];then
     REALPATH=`grealpath "$1" 2>/dev/null`
     if [ $? -ne 0 ];then
      # Something that should work well enough in practice
      OURPWD=$PWD
      cd "$(dirname "$1")" || exit 1
      REALPATH="$PWD/$(basename "$1")"
      cd "$OURPWD" || exit 1
     fi # grealpath
    fi # realpath
   fi # greadlink -f
  fi # readlink -f
  echo "$REALPATH"
}

# Function to remove the last occurrence of a directory from a path
function remove_last_occurrence() {
    echo "$1" | awk -F/ -v dir=$2 '{
        found = 0;
        for (i=NF; i>0; i--) {
            if ($i == dir && found == 0) {
                found = 1;
                continue;
            }
            res = (i==NF ? $i : $i "/" res);
        }
        print res;
    }'
}

# Function to get full path to vast main directory from the script name
function get_vast_path_ends_with_slash_from_this_script_name() {
 VAST_PATH=$(vastrealpath $0)
 VAST_PATH=$(dirname "$VAST_PATH")

 # Remove last occurrences of util, lib, examples
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "util")
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "lib")
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "examples")
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "transients")

 # Make sure no '//' are left in the path (they look ugly)
 VAST_PATH="${VAST_PATH/'//'/'/'}"
 # In case the above line didn't work
 VAST_PATH=$(echo "$VAST_PATH" | sed "s:/'/:/:g")

 # Make sure no quotation marks are left in VAST_PATH
 VAST_PATH=$(echo "$VAST_PATH" | sed "s:'::g")

 # Check that VAST_PATH ends with '/'
 LAST_CHAR_OF_VAST_PATH="${VAST_PATH: -1}"
 if [ "$LAST_CHAR_OF_VAST_PATH" != "/" ];then
  VAST_PATH="$VAST_PATH/"
 fi

 echo "$VAST_PATH"
}

VAST_PATH=$(get_vast_path_ends_with_slash_from_this_script_name "$0")
cd "$VAST_PATH" || { echo "ERROR: update_offline_catalogs.sh cannot cd to the VaST directory '$VAST_PATH'" >&2; exit 1; }
#################################

if [ ! -x lib/catalogs/create_tycho2_list_of_bright_stars_to_exclude_from_transient_search ];then
 echo "Error: Could not find lib/catalogs/create_tycho2_list_of_bright_stars_to_exclude_from_transient_search" >&2
 echo "You need to compile VaST by running 'make' before running the script $0" >&2
 exit 1
fi

# Function to download the Tycho-2 dataset files.
# The Tycho-2 file set is fixed (a frozen catalog), so no directory listing
# is needed - the file names are hardcoded and tried against a chain of
# mirrors. A file that is already present and passes the gzip integrity
# test is never re-downloaded, so an interrupted run resumes where it
# stopped ('--continue-at -' also completes a partial file left by a run
# that was killed mid-transfer).
#
# The mirrors hold the same catalog but not the same .gz files: the unpacked
# tyc2.dat.NN files and ReadMe of scan.sai.msu.ru and tau.kirx.net are
# byte-identical (all 21 compared on 2026-12-01), but tau.kirx.net serves the
# original CDS archives and scan.sai.msu.ru a 2019 recompression that is ~1.6%
# smaller. A partial file can therefore be completed only by the mirror it came
# from - completing it from the other one stitches two different gzip streams
# into a file that fails the integrity test - so a partial file is discarded
# before the file is requested from the next mirror.
#
# A mirror that cannot be reached must cost seconds, not hours. Each request
# gives up after 10 s without a connection and on a transfer slower than
# 1000 bytes/s for 30 s, a file may take at most 600 s (a Tycho-2 file is
# 8-9 MB, so that is ~14 kB/s on average), curl tries each file at most three
# times, and a mirror that fails a file is not asked for the remaining files -
# they go to the next mirror at once. A mirror that trickles data (scan.sai.msu.ru
# was measured at 200-2500 bytes/s on 2026-12-01) would otherwise cost up to an
# hour per file without ever failing outright. Without these limits a GitHub
# Actions runner that could not open TCP connections to scan.sai.msu.ru on
# 2026-11-29 waited for the kernel's TCP connect timeout (~134 s) six times for
# each of the 20 files (curl --retry counts a connect timeout as transient):
# 4.5 hours, before tau.kirx.net, which was reachable all along, was asked.
#
# The mirror order follows the country code, as for the other catalogs:
# scan.sai.msu.ru first in Russia and when the country is not known,
# tau.kirx.net first everywhere else.
get_tycho2_from_scan_with_curl() {
    local mirror_base_url
    local tycho2_mirrors
    local mirror_number=0
    local mirror_failed
    local item
    local n_missing
    local curl_exit_code
    local tycho2_gz_files="tyc2.dat.00.gz tyc2.dat.01.gz tyc2.dat.02.gz tyc2.dat.03.gz tyc2.dat.04.gz tyc2.dat.05.gz tyc2.dat.06.gz tyc2.dat.07.gz tyc2.dat.08.gz tyc2.dat.09.gz tyc2.dat.10.gz tyc2.dat.11.gz tyc2.dat.12.gz tyc2.dat.13.gz tyc2.dat.14.gz tyc2.dat.15.gz tyc2.dat.16.gz tyc2.dat.17.gz tyc2.dat.18.gz tyc2.dat.19.gz"

    # cdsarc.u-strasbg.fr redirects (HTTP 301) to cdsarc.cds.unistra.fr,
    # so the latter is used directly as the authoritative upstream fallback.
    if [ -z "$VAST_COUNTRY_CODE" ] || [ "$VAST_COUNTRY_CODE" = "RU" ]; then
        tycho2_mirrors="http://scan.sai.msu.ru/~kirx/data/tycho2/ http://tau.kirx.net/vast_test_data/tycho2/ https://cdsarc.cds.unistra.fr/ftp/I/259/"
    else
        tycho2_mirrors="http://tau.kirx.net/vast_test_data/tycho2/ http://scan.sai.msu.ru/~kirx/data/tycho2/ https://cdsarc.cds.unistra.fr/ftp/I/259/"
    fi
    for mirror_base_url in $tycho2_mirrors ; do
        mirror_number=$((mirror_number+1))
        echo "Trying Tycho-2 mirror $mirror_base_url" >&2
        # ReadMe is kept for provenance, but its absence is not fatal
        if [ ! -s ReadMe ]; then
            curl --silent --fail --connect-timeout 10 --max-time 60 $VAST_CURL_PROXY --insecure -o ReadMe "${mirror_base_url}ReadMe" 2>/dev/null
        fi
        n_missing=0
        mirror_failed=0
        for item in $tycho2_gz_files ; do
            # keep a complete, integrity-checked file from a previous mirror or run
            if [ -s "$item" ] && gzip -t "$item" 2>/dev/null ; then
                continue
            fi
            n_missing=$((n_missing+1))
            if [ $mirror_failed -eq 1 ]; then
                continue
            fi
            # a partial file left by the previous mirror cannot be completed here
            if [ $mirror_number -gt 1 ]; then
                rm -f "$item"
            fi
            echo "Downloading: $item" >&2
            curl --silent --show-error --fail --connect-timeout 10 --speed-limit 1000 --speed-time 30 --max-time 600 \
                $VAST_CURL_PROXY --insecure --continue-at - --retry 2 --retry-delay 5 \
                --create-dirs -o "$item" "${mirror_base_url}${item}"
            curl_exit_code=$?
            if [ $curl_exit_code -eq 0 ]; then
                if gzip -t "$item" 2>/dev/null ; then
                    n_missing=$((n_missing-1))
                    continue
                fi
                # complete but corrupt (e.g. a partial file from the other mirror
                # completed here): discard so the next mirror downloads it from scratch
                echo "Warning: $item fails the gzip integrity test - discarding it" >&2
                rm -f "$item"
                continue
            fi
            # The transfer failed (no connection, a stall, a trickle or the time
            # limit). The remaining files go to the next mirror. A partial file is
            # left in place: a later mirror of this run starts the file afresh, and
            # the next run resumes it if this mirror is again the first one to answer.
            echo "Warning: $mirror_base_url failed on $item (curl exit code $curl_exit_code) - not asking this mirror for the remaining files" >&2
            mirror_failed=1
        done
        if [ "$n_missing" -eq 0 ]; then
            echo "All Tycho-2 files downloaded successfully" >&2
            return 0
        fi
        echo "Warning: $n_missing Tycho-2 file(s) still missing after trying $mirror_base_url" >&2
    done
    echo "ERROR: could not obtain a complete Tycho-2 copy from any of the mirrors" >&2
    return 1
}


function check_if_curl_is_too_old_to_attempt_HTTPS() {
    # Get the curl version
    curl_version=$(curl --version | head -n 1 | awk '{print $2}')
    
    # Use awk to compare versions without relying on sort -V
    curl_too_old=$(echo "$curl_version" | awk -F. '
        BEGIN { min_maj=7; min_min=34; min_patch=0; result="false" }
        {
            maj = $1 + 0;
            min = $2 + 0;
            patch = $3 + 0;
            
            if (maj < min_maj) { result="true" }
            else if (maj == min_maj && min < min_min) { result="true" }
            else if (maj == min_maj && min == min_min && patch < min_patch) { result="true" }
        }
        END { print result }
    ')
    
    echo $curl_too_old
}


function vastrealpath() {
  # On Linux, just go for the fastest option which is 'readlink -f'
  REALPATH=$(readlink -f "$1" 2>/dev/null)
  if [ $? -ne 0 ];then
   # If we are on Mac OS X system, GNU readlink might be installed as 'greadlink'
   REALPATH=$(greadlink -f "$1" 2>/dev/null)
   if [ $? -ne 0 ];then
    REALPATH=$(realpath "$1" 2>/dev/null)
    if [ $? -ne 0 ];then
     REALPATH=$(grealpath "$1" 2>/dev/null)
     if [ $? -ne 0 ];then
      # Something that should work well enough in practice
      OURPWD=$PWD
      cd "$(dirname "$1")"
      REALPATH="$PWD/$(basename "$1")"
      cd "$OURPWD"
     fi # grealpath
    fi # realpath
   fi # greadlink -f
  fi # readlink -f
  echo "$REALPATH"
}

# Function to remove the last occurrence of a directory from a path
remove_last_occurrence() {                                         
    echo "$1" | awk -F/ -v dir=$2 '{
        found = 0;
        for (i=NF; i>0; i--) {
            if ($i == dir && found == 0) {
                found = 1;
                continue;
            }
            res = (i==NF ? $i : $i "/" res);
        }
        print res;
    }'
}

# Function to get full path to vast main directory from the script name
get_vast_path_ends_with_slash_from_this_script_name() {
 VAST_PATH=$(vastrealpath $0)
 VAST_PATH=$(dirname "$VAST_PATH")

 # Remove last occurrences of util, lib, examples
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "util")
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "lib")
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "examples")
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "transients")

 # Make sure no '//' are left in the path (they look ugly)
 VAST_PATH="${VAST_PATH/'//'/'/'}"
 # In case the above line didn't work
 VAST_PATH=$(echo "$VAST_PATH" | sed "s:/'/:/:g")

 # Make sure no quotation marks are left in VAST_PATH
 VAST_PATH=$(echo "$VAST_PATH" | sed "s:'::g")

 # Check that VAST_PATH ends with '/'
 LAST_CHAR_OF_VAST_PATH="${VAST_PATH: -1}"
 if [ "$LAST_CHAR_OF_VAST_PATH" != "/" ];then
  VAST_PATH="$VAST_PATH/"
 fi

 echo "$VAST_PATH"
}


VASTDIR=$(get_vast_path_ends_with_slash_from_this_script_name "$0")

cd "$VASTDIR" || exit 1

# By default, do not download VSX and astorb.dat if they were not downloaded earlier
DOWNLOAD_EVERYTHING=0
if [ ! -z "$1" ];then
 DOWNLOAD_EVERYTHING=1
fi

if [ ! -d lib/catalogs ];then
 echo "ERROR locating lib/catalogs" >&2
 exit 1
fi

# The older version of curl use a version of TLS protocol that may not be supported by modern web servers,
# so the connection may fail even before the certificate exchange when the --insecure option will take effect.
# Use plain HTTP if curl is old.
if [[ $(check_if_curl_is_too_old_to_attempt_HTTPS) == false ]]; then
 # curl is new enough to attempt HTTPS

 # Get the country code using the centralized script with caching
 if [ -z "$VAST_COUNTRY_CODE" ];then
  VAST_COUNTRY_CODE=$("${VASTDIR}lib/get_country_code.sh")
 fi
 if [ -z "$VAST_COUNTRY_CODE" ];then
  # Fallback in case the script fails
  VAST_COUNTRY_CODE="RU"
 fi
 
 # The country code decides which mirror is tried FIRST, not which mirror exists.
 # It used to decide membership: a non-RU host set LOCAL_SERVER=kirx.net and never had
 # any other address to fall back to. By 2026-08-29 (seen in CI logs) the kirx.net mirror
 # had re-published asassnv.csv from the ASAS-SN web export, which is now capped at 1000
 # rows, and served a 643888-byte stub in place of the 443 MB catalog. The size floor
 # below correctly refused it, but with no second mirror to try, every non-RU host simply
 # lost the catalog - while scan.sai.msu.ru was serving a complete copy the whole time.
 if [ "$VAST_COUNTRY_CODE" == "RU" ];then
  #LOCAL_SERVER="http://scan.sai.msu.ru/~kirx/vast_catalogs"
  LOCAL_SERVER="https://scan.sai.msu.ru/~kirx/vast_catalogs"
  #LOCAL_SERVER="https://kirx.net/~kirx/vast_catalogs"
  ALTERNATIVE_SERVER="https://kirx.net/~kirx/vast_catalogs"
 else
  LOCAL_SERVER="https://kirx.net/~kirx/vast_catalogs"
  ALTERNATIVE_SERVER="https://scan.sai.msu.ru/~kirx/vast_catalogs"
 fi
else
 # curl is too old to attempt HTTPS, we'll do plain HTTP instead
 LOCAL_SERVER="http://scan.sai.msu.ru/~kirx/vast_catalogs"
 ALTERNATIVE_SERVER="http://kirx.net/~kirx/vast_catalogs"
fi

export LOCAL_SERVER
export ALTERNATIVE_SERVER

# Get current date from the system clock
CURRENT_DATE_UNIXSEC=`date +%s`

cd "$VASTDIR" || exit 1

# Only one copy of this script may download at a time.
#
# Every download writes to a fixed temporary name in the VaST directory
# (asassnv.csv, astorb_dat_new.gz, ...) and does so with 'curl --continue-at -'.
# That resume is deliberate and valuable - it is what lets a 400 MB catalog
# arrive in pieces over an unstable link - but it means two copies of this
# script running at once would resume and append to each other's partial file
# and produce garbage. Concurrency is not hypothetical: transient candidates are
# identified in parallel (util/transients/report_transient.sh runs
# check_catalogs_offline in a background branch), and nine of them were caught
# running simultaneously when the 2026-09-14 CI job was killed.
#
# A lock DIRECTORY is used because mkdir is atomic on every POSIX filesystem,
# needs no helper binary, and works identically on Linux, macOS, FreeBSD and
# busybox. Failing to take it is not an error: whoever holds it is already doing
# the work, so we simply skip the downloads and carry on to the checks below.
CATALOG_UPDATE_LOCK_DIR="lib/catalogs/.update_offline_catalogs.lock"
: "${CATALOG_UPDATE_LOCK_STALE_SEC:=7200}"
CATALOG_UPDATE_LOCK_IS_OURS=0
SKIP_CATALOG_DOWNLOADS=0

release_catalog_update_lock() {
 if [ "$CATALOG_UPDATE_LOCK_IS_OURS" -eq 1 ] 2>/dev/null ;then
  rmdir "$CATALOG_UPDATE_LOCK_DIR" 2>/dev/null
  CATALOG_UPDATE_LOCK_IS_OURS=0
 fi
}

if mkdir "$CATALOG_UPDATE_LOCK_DIR" 2>/dev/null ;then
 CATALOG_UPDATE_LOCK_IS_OURS=1
 # Released on every exit path, of which this script has many.
 trap release_catalog_update_lock EXIT
elif [ ! -d "$CATALOG_UPDATE_LOCK_DIR" ];then
 # mkdir failed and no lock is there - the directory is not writable, or
 # lib/catalogs is missing. Do not let the locking itself become a reason not
 # to update: carry on unlocked, exactly as before this was introduced.
 echo "WARNING: cannot create the catalog update lock $CATALOG_UPDATE_LOCK_DIR - proceeding without it" >&2
else
 # Somebody else holds it. Steal it only if it is old enough that the holder
 # cannot plausibly still be alive (a machine that was powered off mid-download
 # would otherwise never update its catalogs again).
 CATALOG_UPDATE_LOCK_UNIXSEC=`stat -c "%Y" "$CATALOG_UPDATE_LOCK_DIR" 2>/dev/null`
 if [ -z "$CATALOG_UPDATE_LOCK_UNIXSEC" ];then
  CATALOG_UPDATE_LOCK_UNIXSEC=`stat -f "%m" "$CATALOG_UPDATE_LOCK_DIR" 2>/dev/null`
 fi
 CATALOG_UPDATE_LOCK_AGE_SEC=""
 if [ -n "$CATALOG_UPDATE_LOCK_UNIXSEC" ];then
  CATALOG_UPDATE_LOCK_AGE_SEC=$(( CURRENT_DATE_UNIXSEC - CATALOG_UPDATE_LOCK_UNIXSEC ))
 fi
 if [ -n "$CATALOG_UPDATE_LOCK_AGE_SEC" ] && [ "$CATALOG_UPDATE_LOCK_AGE_SEC" -gt "$CATALOG_UPDATE_LOCK_STALE_SEC" ] 2>/dev/null ;then
  echo "WARNING: the catalog update lock $CATALOG_UPDATE_LOCK_DIR is $CATALOG_UPDATE_LOCK_AGE_SEC seconds old - assuming it was left behind and taking it over" >&2
  rmdir "$CATALOG_UPDATE_LOCK_DIR" 2>/dev/null
  if mkdir "$CATALOG_UPDATE_LOCK_DIR" 2>/dev/null ;then
   CATALOG_UPDATE_LOCK_IS_OURS=1
   trap release_catalog_update_lock EXIT
  else
   SKIP_CATALOG_DOWNLOADS=1
  fi
 else
  SKIP_CATALOG_DOWNLOADS=1
 fi
 if [ "$SKIP_CATALOG_DOWNLOADS" -eq 1 ];then
  echo "Another copy of $0 is updating the catalogs right now - not downloading anything in this run" >&2
 fi
fi

for FILE_TO_UPDATE in ObsCodes.html astorb.dat lib/catalogs/vsx.dat lib/catalogs/asassnv.csv ;do

 # Another copy of this script holds the download lock; it will fetch whatever
 # is missing, so there is nothing useful for us to do here.
 if [ "$SKIP_CATALOG_DOWNLOADS" -eq 1 ];then
  continue
 fi

 #can't have output here as it goes straight to the transient candidates list
 #echo "$0 is checking $FILE_TO_UPDATE"

 NEED_TO_UPDATE_THE_FILE=0

 # check if the file is there at all
 if [ ! -s "$FILE_TO_UPDATE" ];then
  echo "There is no file $FILE_TO_UPDATE or it is empty" >&2
  if [ $DOWNLOAD_EVERYTHING -eq 1 ] ;then
   NEED_TO_UPDATE_THE_FILE=1
  else
   echo "No need to update $FILE_TO_UPDATE" >&2
   continue
  fi 
  #
 else
  # First try Linux-style stat
  FILE_MODIFICATION_DATE=`stat -c "%Y" "$FILE_TO_UPDATE" 2>/dev/null`
  if [ $? -ne 0 ];then
   FILE_MODIFICATION_DATE=`stat -f "%m" "$FILE_TO_UPDATE" 2>/dev/null`
   if [ $? -ne 0 ];then
    echo "ERROR cannot get modification time for $FILE_TO_UPDATE" >&2
    exit 1
   fi
  fi
  # Check that FILE_MODIFICATION_DATE actually contains Unix seconds
  re='^[0-9]+$'
  if ! [[ $FILE_MODIFICATION_DATE =~ $re ]] ; then
   echo "ERROR inappropriate content of FILE_MODIFICATION_DATE=$FILE_MODIFICATION_DATE" >&2
   exit 1
  fi
 fi

 if [ $NEED_TO_UPDATE_THE_FILE -eq 0 ];then 
  # 2592000 seconds is 30 days
  # 4320000 seconds is 50 days - astorb.dat is supposed to provide 1" accuracy 
  # asteroid positions for +/-50 days of the file download.
  # See details at https://asteroid.lowell.edu/main/astorb/
  if [ $[$CURRENT_DATE_UNIXSEC-$FILE_MODIFICATION_DATE] -gt 4320000 ];then
   NEED_TO_UPDATE_THE_FILE=1
  fi
 fi
 
 # Check the catalog that is ALREADY installed, not just the ones we download.
 # Nothing else ever re-examines an installed catalog, so a file that arrived
 # incomplete stays in place and degrades every run silently - which is exactly
 # what happened on ariel with the 1000-record asassnv.csv stub. An implausibly
 # small catalog is re-downloaded regardless of its age.
 if [ -s "$FILE_TO_UPDATE" ];then
  INSTALLED_CATALOG_SIZE_BYTES=`get_file_size_in_bytes "$FILE_TO_UPDATE"`
  MINIMUM_CATALOG_SIZE_BYTES=`get_catalog_minimum_expected_size_in_bytes "$FILE_TO_UPDATE"`
  if [ -n "$INSTALLED_CATALOG_SIZE_BYTES" ] && [ "$MINIMUM_CATALOG_SIZE_BYTES" -gt 0 ] 2>/dev/null ;then
   if [ "$INSTALLED_CATALOG_SIZE_BYTES" -lt "$MINIMUM_CATALOG_SIZE_BYTES" ] 2>/dev/null ;then
    echo "WARNING: the installed $FILE_TO_UPDATE is only $INSTALLED_CATALOG_SIZE_BYTES bytes, far below the $MINIMUM_CATALOG_SIZE_BYTES bytes expected - it is incomplete and will be re-downloaded" >&2
    NEED_TO_UPDATE_THE_FILE=1
   fi
  fi
 fi

 if [ "$1" == "force" ];then
  echo "Forcing the catalog update per user request" >&2
  NEED_TO_UPDATE_THE_FILE=1
  # An explicit force is the operator saying "try again now", so a remembered
  # failure must not stand in the way.
  forget_catalog_download_failure "$FILE_TO_UPDATE"
 fi

 # Do not re-attempt a download that has just failed. Without this a source
 # that cannot be fixed from here - a mirror serving a truncated catalog, an
 # upstream that is down - is re-fetched on every single call of this script,
 # and this script runs once per transient candidate.
 if [ $NEED_TO_UPDATE_THE_FILE -eq 1 ];then
  if recent_catalog_download_failure "$FILE_TO_UPDATE" ;then
   echo "Not re-downloading $FILE_TO_UPDATE: it failed less than $CATALOG_DOWNLOAD_FAILURE_COOLDOWN_SEC seconds ago (remove `catalog_download_failure_marker_name "$FILE_TO_UPDATE"`, or run with 'force', to try again now)" >&2
   NEED_TO_UPDATE_THE_FILE=0
  fi
 fi

 # Update the file if needed
 if [ $NEED_TO_UPDATE_THE_FILE -eq 1 ];then
  echo "######### Updating $FILE_TO_UPDATE #########" >&2 
  CURL_COMMAND=""
  CURL_LOCAL_COMMAND=""
  # A third source, tried after the other two; only some catalogs have one.
  CURL_SECOND_FALLBACK_COMMAND=""
  UNPACK_COMMAND=""
  TMP_OUTPUT=""
  # Optional catalogs are the ones the transient search can run without (it will just skip
  # the corresponding identification step). A failed/empty download of an optional catalog is
  # reported as a WARNING (see CATALOG_FAILURE_LEVEL below) and is NOT fatal to the update run.
  CATALOG_IS_OPTIONAL=0
  if [ "$FILE_TO_UPDATE" == "ObsCodes.html" ];then
   TMP_OUTPUT="ObsCodes.html_new"
   # The two mirrors first, in the country-code order used for the other catalogs,
   # then the MPC original. The scan.sai.msu.ru URL used to be hard-coded first for
   # everyone, so a host that could not reach scan.sai.msu.ru waited for it on every
   # update before asking anyone else. A mirror without the file answers with a short
   # error page, which the 50 kB size floor rejects so the next source gets its turn.
   CURL_LOCAL_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT $LOCAL_SERVER/ObsCodes.html"
   CURL_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT $ALTERNATIVE_SERVER/ObsCodes.html"
   CURL_SECOND_FALLBACK_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT https://www.minorplanetcenter.net/iau/lists/ObsCodes.html"
   UNPACK_COMMAND="ls $TMP_OUTPUT"
   DOWNLOAD_TARGET_FILE="$TMP_OUTPUT"
  fi
  if [ "$FILE_TO_UPDATE" == "astorb.dat" ];then
   TMP_OUTPUT="astorb_dat_new"
   CURL_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT.gz https://ftp.lowell.edu/pub/elgb/astorb.dat.gz"
   CURL_LOCAL_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT.gz $LOCAL_SERVER/astorb.dat.gz"
   UNPACK_COMMAND="gunzip $TMP_OUTPUT.gz"
   DOWNLOAD_TARGET_FILE="$TMP_OUTPUT.gz"
  fi
  if [ "$FILE_TO_UPDATE" == "lib/catalogs/vsx.dat" ];then
   TMP_OUTPUT="vsx.dat"
   # Both mirrors carry vsx.dat.gz, so try the other mirror before going upstream,
   # as for asassnv.csv. Outside Russia the chain used to be kirx.net -> CDS FTP only:
   # on 2026-11-11 CDS answered neither FTP nor HTTPS from tau.kirx.net, so a host without
   # an installed copy depended on kirx.net alone, though scan.sai.msu.ru had the same file.
   CURL_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT.gz $ALTERNATIVE_SERVER/vsx.dat.gz"
   CURL_LOCAL_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT.gz $LOCAL_SERVER/vsx.dat.gz"
   CURL_SECOND_FALLBACK_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT.gz ftp://cdsarc.u-strasbg.fr/pub/cats/B/vsx/vsx.dat.gz"
   UNPACK_COMMAND="gunzip $TMP_OUTPUT.gz"
   DOWNLOAD_TARGET_FILE="$TMP_OUTPUT.gz"
  fi
  if [ "$FILE_TO_UPDATE" == "lib/catalogs/asassnv.csv" ];then
   # The ASASSN-V catalog is only used to annotate transient candidates; the search can proceed
   # without it, so a failed/empty download must not abort the whole run.
   CATALOG_IS_OPTIONAL=1
   TMP_OUTPUT="asassnv.csv"
   # The fallback used to point at https://asas-sn.osu.edu/variables.csv, the
   # ASAS-SN web export. As of Sep 2026 that endpoint is capped at 1000 of the
   # ~688000 records and returns 643888 bytes - byte-identical to the stub the
   # kirx.net mirror re-published from it (md5 9ff002b36b5f8e87cb6eb3da65743a79),
   # and unchanged by page= or per_page= parameters. A fallback that returns the
   # same bytes as the source it is falling back from is not a fallback at all.
   # Fall back to the OTHER mirror instead: both carry the full catalog, and the
   # country code above now decides only which one is tried first.
   #
   # When neither mirror can deliver, go to the source itself: the "Full Dataset"
   # that https://asas-sn.osu.edu/variables links to under "Export V-Band Data".
   # It is asassn_catalog_full.csv in a public Google Drive folder, 541282135 bytes,
   # 687695 records, 2022-03-22 - the V-band database has not changed since its
   # "Database Updated: 08/10/2021", so this is the current catalog, not an old one.
   # It is in the database layout (82 columns); normalise_asassnv_catalog_layout()
   # converts it after the download. The drive.usercontent.google.com form of the URL
   # downloads without the "can't scan this file for viruses" interstitial page that
   # drive.google.com shows for large files (confirm=t); it is not a documented
   # interface, and if Google changes it the header and size checks will reject
   # whatever comes back and the mirrors remain the primary sources.
   # To find the file again: open the "Full Dataset" link on that page and take the
   # file ID from the asassn_catalog_full.csv entry.
   #
   # If a query-string URL is ever put back here, note that it must NOT be wrapped
   # in escaped quotes: these command strings are run as unquoted "$1" inside
   # attempt_download_with_resume(), which word-splits them but does NOT perform
   # quote removal, so \" reaches curl as part of the URL and curl refuses it with
   #   curl: (3) URL rejected: Port number was not a decimal number between 0 and 65535
   # That is what silently disabled this fallback once before. Bare '?' and '&' are
   # safe: word splitting does not re-parse shell operators.
   CURL_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT $ALTERNATIVE_SERVER/asassnv.csv"
   CURL_LOCAL_COMMAND="curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT $LOCAL_SERVER/asassnv.csv"
   CURL_SECOND_FALLBACK_COMMAND="curl $VAST_CURL_PROXY --location --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --continue-at - --output $TMP_OUTPUT https://drive.usercontent.google.com/download?id=136bTIHxANp9C2WxizkST-lJ4eWNzkE7N&export=download&confirm=t"
   UNPACK_COMMAND=""
   DOWNLOAD_TARGET_FILE="$TMP_OUTPUT"
  fi
  # The label of this catalog's download and validation failure messages. This
  # script's stderr ends up in the transient report: make_report_in_HTML.sh runs
  # it with stderr captured in the filtering log, and check_catalogs_offline runs
  # it for every candidate while asassnv.csv is missing. There, an ERROR line
  # fails the whole field (unmw marks it red and skips its monitoring ingest, and
  # the source-monitoring block of transient_factory_test31.sh does not measure
  # it). That is right for a catalog the search needs and does not have, wrong for
  # an optional one, and wrong for a failed REFRESH while a usable copy stays
  # installed - note_catalog_update_failure() reports that outcome as a WARNING,
  # so the messages leading up to it must not say ERROR either.
  CATALOG_FAILURE_LEVEL="ERROR"
  if [ "$CATALOG_IS_OPTIONAL" -eq 1 ];then
   CATALOG_FAILURE_LEVEL="WARNING"
  elif [ -s "$FILE_TO_UPDATE" ];then
   # The same test as in note_catalog_update_failure()
   INSTALLED_CATALOG_SIZE_BYTES=`get_file_size_in_bytes "$FILE_TO_UPDATE"`
   INSTALLED_CATALOG_MINIMUM_SIZE_BYTES=`get_catalog_minimum_expected_size_in_bytes "$FILE_TO_UPDATE"`
   if [ -z "$INSTALLED_CATALOG_SIZE_BYTES" ] || [ "$INSTALLED_CATALOG_MINIMUM_SIZE_BYTES" -le 0 ] 2>/dev/null || [ "$INSTALLED_CATALOG_SIZE_BYTES" -ge "$INSTALLED_CATALOG_MINIMUM_SIZE_BYTES" ] 2>/dev/null ;then
    CATALOG_FAILURE_LEVEL="WARNING"
   fi
  fi
  if [ -z "$CURL_COMMAND" ];then
   echo "ERROR CURL_COMMAND is not set" >&2
   exit 1
  fi
  if [ -z "$CURL_LOCAL_COMMAND" ];then
   echo "ERROR CURL_LOCAL_COMMAND is not set" >&2
   exit 1
  fi
  if [ -z "$TMP_OUTPUT" ];then
   echo "ERROR TMP_OUTPUT is not set" >&2
   exit 1
  fi
  
  
  # Remove a stale unpacked temporary from a previous run. A partial .gz
  # download from a previous run is deliberately KEPT: the download commands
  # use '--continue-at -' so this run resumes it instead of starting over,
  # and the gzip integrity test in attempt_download_with_resume() protects
  # against resuming a file the remote server has regenerated since.
  if [ -f "$TMP_OUTPUT" ];then
   rm -f "$TMP_OUTPUT"
  fi

  # Try the sources in order: the mirror chosen by country code, then the fallback,
  # then - for the catalogs that have one - the second fallback. Each one is skipped
  # without downloading if it advertises a stub (see download_catalog_from_source()).
  # download_catalog_from_source() also records in DOWNLOAD_URL_USED which URL the
  # file came from, so the size check below asks that same source what it thinks
  # the file size is.
  CATALOG_DOWNLOAD_SUCCEEDED=0
  download_catalog_from_source "$CURL_LOCAL_COMMAND" "$DOWNLOAD_TARGET_FILE" "$FILE_TO_UPDATE"
  if [ $? -eq 0 ];then
   CATALOG_DOWNLOAD_SUCCEEDED=1
  else
   for FALLBACK_DOWNLOAD_COMMAND in "$CURL_COMMAND" "$CURL_SECOND_FALLBACK_COMMAND" ;do
    if [ -z "$FALLBACK_DOWNLOAD_COMMAND" ];then
     continue
    fi
    # Clean up the possible incomplete download - the next source may not serve
    # exactly the same version of the file, so resuming across sources is unsafe
    if [ -f "$TMP_OUTPUT" ];then
     rm -f "$TMP_OUTPUT"
    fi
    if [ -f "$TMP_OUTPUT".gz ];then
     rm -f "$TMP_OUTPUT".gz
    fi
    echo "Failed to download $FILE_TO_UPDATE from $DOWNLOAD_URL_USED, falling back to the next source" >&2
    download_catalog_from_source "$FALLBACK_DOWNLOAD_COMMAND" "$DOWNLOAD_TARGET_FILE" "$FILE_TO_UPDATE"
    if [ $? -eq 0 ];then
     CATALOG_DOWNLOAD_SUCCEEDED=1
     break
    fi
   done
  fi
  if [ $CATALOG_DOWNLOAD_SUCCEEDED -ne 1 ];then
   echo "$CATALOG_FAILURE_LEVEL: could not download $FILE_TO_UPDATE from any source" >&2
   # Keep the partial .gz download (if any): the next update run will resume
   # it, so even repeatedly failing runs make forward progress on a large
   # catalog over an unstable connection.
   if [ -f "$TMP_OUTPUT" ];then
    rm -f "$TMP_OUTPUT"
   fi
   note_catalog_update_failure "$FILE_TO_UPDATE"
   continue
  fi
  echo "TMP_OUTPUT=$TMP_OUTPUT" >&2
  # If we are still here, we downloaded the catalog, one way or the other
  if [ ! -z "$UNPACK_COMMAND" ];then
   echo "### UNPACK_COMMAND ###
We are currently at $PWD
Will run the unpack command: $UNPACK_COMMAND" >&2
   # The output of this ls run makes me nervous as on of the files does not exist
   $UNPACK_COMMAND
   if [ $? -ne 0 ];then
    echo "ERROR running $UNPACK_COMMAND" >&2
    note_catalog_update_failure "$FILE_TO_UPDATE"
    continue
   else
    echo "Unpack complete" >&2
   fi
  fi
  if [ ! -s "$TMP_OUTPUT" ];then
   echo "$CATALOG_FAILURE_LEVEL: $TMP_OUTPUT is EMPTY!" >&2
   if [ -f "$TMP_OUTPUT" ];then
    rm -f "$TMP_OUTPUT"
   fi
   note_catalog_update_failure "$FILE_TO_UPDATE"
   continue
  fi
  # Size sanity check for plain (non-gzip) catalog downloads. The .gz
  # catalogs are protected by the gzip integrity test in
  # attempt_download_with_resume(), but a plain-file download can be
  # truncated with curl still reporting success: the live ASAS-SN endpoint
  # streams the CSV with no Content-Length, so a stream that ends early but
  # cleanly looks like a complete download (this replaced a good asassnv.csv
  # with a truncated one on ariel in Aug 2026). Refuse to replace an
  # existing catalog with a new file smaller than 80 percent of the old one:
  # real catalog releases never shrink that much. To override a false alarm
  # (a genuinely much smaller new catalog version), remove the old file and
  # re-run the update.
  case "$DOWNLOAD_TARGET_FILE" in
   *.gz)
    ;;
   *)
    NEW_CATALOG_SIZE_BYTES=`get_file_size_in_bytes "$TMP_OUTPUT"`

    # (a) Did we receive everything the server promised? A short transfer with
    # a known Content-Length makes curl fail, but only when the server sends
    # one - so check explicitly rather than trusting the exit code. Skipped
    # when the server advertises no size (the live ASAS-SN endpoint).
    REMOTE_CATALOG_SIZE_BYTES=`get_remote_content_length "$DOWNLOAD_URL_USED"`
    if [ -n "$REMOTE_CATALOG_SIZE_BYTES" ] && [ -n "$NEW_CATALOG_SIZE_BYTES" ];then
     if [ "$REMOTE_CATALOG_SIZE_BYTES" -gt 0 ] 2>/dev/null ;then
      if [ "$NEW_CATALOG_SIZE_BYTES" -ne "$REMOTE_CATALOG_SIZE_BYTES" ] 2>/dev/null ;then
       echo "$CATALOG_FAILURE_LEVEL: the downloaded $TMP_OUTPUT is $NEW_CATALOG_SIZE_BYTES bytes but $DOWNLOAD_URL_USED advertises $REMOTE_CATALOG_SIZE_BYTES - the transfer is incomplete, keeping the old file" >&2
       rm -f "$TMP_OUTPUT"
       note_catalog_update_failure "$FILE_TO_UPDATE"
       continue
      fi
     fi
    fi

    # The ASAS-SN catalog may arrive in the database layout (from Google Drive, or
    # from a mirror that republished that file) - convert it before the checks
    # below, which must judge the file VaST will actually read. This has to come
    # after (a), which compares the download with the size the server promised.
    if [ "$FILE_TO_UPDATE" == "lib/catalogs/asassnv.csv" ];then
     if ! normalise_asassnv_catalog_layout "$TMP_OUTPUT" ;then
      echo "$CATALOG_FAILURE_LEVEL: could not convert the downloaded $TMP_OUTPUT to the layout VaST reads - keeping the old file" >&2
      rm -f "$TMP_OUTPUT"
      note_catalog_update_failure "$FILE_TO_UPDATE"
      continue
     fi
     NEW_CATALOG_SIZE_BYTES=`get_file_size_in_bytes "$TMP_OUTPUT"`
    fi

    # (b) Is the file cut off in the middle of a record? The test is chosen per
    # catalog - see verify_catalog_structure().
    if ! verify_catalog_structure "$TMP_OUTPUT" "$FILE_TO_UPDATE" ;then
     echo "$CATALOG_FAILURE_LEVEL: the downloaded $TMP_OUTPUT does not look like a complete catalog file - keeping the old file" >&2
     rm -f "$TMP_OUTPUT"
     note_catalog_update_failure "$FILE_TO_UPDATE"
     continue
    fi

    # (c) Is it implausibly small in absolute terms? This is the check that
    # catches a well-formed but drastically incomplete catalog served by a
    # mirror, including on a fresh install where (d) below has nothing to
    # compare against. See get_catalog_minimum_expected_size_in_bytes().
    MINIMUM_CATALOG_SIZE_BYTES=`get_catalog_minimum_expected_size_in_bytes "$FILE_TO_UPDATE"`
    if [ -n "$NEW_CATALOG_SIZE_BYTES" ] && [ "$MINIMUM_CATALOG_SIZE_BYTES" -gt 0 ] 2>/dev/null ;then
     if [ "$NEW_CATALOG_SIZE_BYTES" -lt "$MINIMUM_CATALOG_SIZE_BYTES" ] 2>/dev/null ;then
      echo "$CATALOG_FAILURE_LEVEL: the downloaded $TMP_OUTPUT is only $NEW_CATALOG_SIZE_BYTES bytes, far below the $MINIMUM_CATALOG_SIZE_BYTES bytes expected for $FILE_TO_UPDATE - the source is serving an incomplete catalog, keeping the old file" >&2
      rm -f "$TMP_OUTPUT"
      note_catalog_update_failure "$FILE_TO_UPDATE"
      continue
     fi
    fi

    # (d) Never replace a good catalog with a much smaller one. Real releases
    # do not shrink by 20 percent. To override a false alarm (a genuinely much
    # smaller new version), remove the old file and re-run the update.
    if [ -s "$FILE_TO_UPDATE" ];then
     OLD_CATALOG_SIZE_BYTES=`get_file_size_in_bytes "$FILE_TO_UPDATE"`
     # If the sizes cannot be determined, skip the check (fail open)
     if [ -n "$OLD_CATALOG_SIZE_BYTES" ] && [ -n "$NEW_CATALOG_SIZE_BYTES" ];then
      if ! echo "$NEW_CATALOG_SIZE_BYTES $OLD_CATALOG_SIZE_BYTES" | awk '{exit !($1+0 >= 0.8*$2)}' ;then
       echo "$CATALOG_FAILURE_LEVEL: the downloaded $TMP_OUTPUT ($NEW_CATALOG_SIZE_BYTES bytes) is suspiciously smaller than the current $FILE_TO_UPDATE ($OLD_CATALOG_SIZE_BYTES bytes) - looks like a truncated download, keeping the old file (remove $FILE_TO_UPDATE and re-run the update to override)" >&2
       rm -f "$TMP_OUTPUT"
       note_catalog_update_failure "$FILE_TO_UPDATE"
       continue
      fi
     fi
    fi
    ;;
  esac
  mv "$TMP_OUTPUT" "$FILE_TO_UPDATE" && touch "$FILE_TO_UPDATE" && echo "Moved $TMP_OUTPUT to $FILE_TO_UPDATE" >&2
  echo "Successfully updated $FILE_TO_UPDATE" >&2
  forget_catalog_download_failure "$FILE_TO_UPDATE"
 fi

done

# Prime the local lookup indexes here, before candidate searches fan out.
# This checks the installed files independently, including pre-existing
# catalogs. Read-only installations and older binaries can still scan them.
if [ -x lib/catalogs/check_catalogs_offline ];then
 lib/catalogs/check_catalogs_offline --prepare-indexes >/dev/null 2>&1 || :
fi

### Check if the  Bright  Star  Catalogue  (BSC) has been downloaded
# Both mirrors carry an identical copy of the catalog (the CDS original, V/50, is not used).
# The download used to come from LOCAL_SERVER alone and without --fail, so outside Russia it
# depended on kirx.net only, and an HTTP error page was saved as the catalog. Now each mirror
# is tried in turn, a download is installed only if it looks like the complete catalog, and
# a complete copy already on disk is reused when only the lists made from it are missing.
# The download goes to a per-process name and is renamed into place: unmw links lib/catalogs
# of every field's working copy to the reference copy, so concurrent runs share this directory.
BSC_MINIMUM_RECORDS_WITH_COORDINATES=9000
if [ ! -s "lib/catalogs/bright_star_catalog_original.txt" ] || [ ! -s "lib/catalogs/bright_star_catalog_radeconly.txt" ] || [ ! -s "lib/catalogs/brightbright_star_catalog_radeconly.txt" ] ;then
 BSC_IS_USABLE=0
 if [ "$(count_bright_star_catalog_records_with_coordinates lib/catalogs/bright_star_catalog_original.txt)" -ge "$BSC_MINIMUM_RECORDS_WITH_COORDINATES" ] 2>/dev/null ;then
  BSC_IS_USABLE=1
 else
  echo "Downloading the Bright Star Catalogue" >&2
  BSC_DOWNLOAD_TMP="lib/catalogs/bright_star_catalog_original.txt.download$$"
  for BSC_SERVER in "$LOCAL_SERVER" "$ALTERNATIVE_SERVER" ;do
   rm -f "$BSC_DOWNLOAD_TMP"
   if ! curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --retry-delay 30 --speed-limit 1000 --speed-time 30 --max-time $CATALOG_DOWNLOAD_TIMEOUT_SEC --insecure --silent --show-error --fail --output "$BSC_DOWNLOAD_TMP" "$BSC_SERVER/bright_star_catalog_original.txt" ;then
    echo "Could not download $BSC_SERVER/bright_star_catalog_original.txt" >&2
    continue
   fi
   BSC_RECORDS_WITH_COORDINATES=$(count_bright_star_catalog_records_with_coordinates "$BSC_DOWNLOAD_TMP")
   if [ "$BSC_RECORDS_WITH_COORDINATES" -ge "$BSC_MINIMUM_RECORDS_WITH_COORDINATES" ] 2>/dev/null ;then
    mv -f "$BSC_DOWNLOAD_TMP" lib/catalogs/bright_star_catalog_original.txt && BSC_IS_USABLE=1
    break
   fi
   echo "$BSC_SERVER/bright_star_catalog_original.txt has only $BSC_RECORDS_WITH_COORDINATES records with coordinates (the complete catalog has 9096) - not using it" >&2
  done
  rm -f "$BSC_DOWNLOAD_TMP"
 fi
 if [ $BSC_IS_USABLE -eq 1 ];then
  echo "Extracting the R.A. Dec. list (all BSC)" >&2
  cat lib/catalogs/bright_star_catalog_original.txt | grep -v -e 'NOVA' -e '47    Tuc' -e 'M 31' -e 'NGC 2281' -e 'M 67' -e 'NGC 2808' | while IFS= read -r STR ;do 
   echo "${STR:75:2}:${STR:77:2}:${STR:79:4} ${STR:83:3}:${STR:86:2}:${STR:88:2}" 
  done > lib/catalogs/bright_star_catalog_radeconly.txt
  echo "Extracting the R.A. Dec. list (stars brighter than mag 4)" >&2
  # Exact lines, no trimming, Without '-r' option, any backslashes in the input will be discarded. You should almost always use the -r option with read.
  cat lib/catalogs/bright_star_catalog_original.txt | grep -v -e 'NOVA' -e '47    Tuc' -e 'M 31' -e 'NGC 2281' -e 'M 67' -e 'NGC 2808' | while IFS= read -r STR ;do 
   #echo "#$STR#"
   MAG=${STR:102:4}
   if [ -z "$MAG" ];then
    continue
   fi
   # get rid of white spaces
   MAG=`echo $MAG`
   # https://stackoverflow.com/questions/806906/how-do-i-test-if-a-variable-is-a-number-in-bash
   re='^[+-]?[0-9]+([.][0-9]+)?$'
   if ! [[ $MAG =~ $re ]] ; then
    echo "TEST ERROR: $MAG" >&2
    continue
   fi
   # Make sure we have the proper format
   MAG=`echo "$MAG" | awk '{printf "%.2f", $1}'`
   TEST=`echo "$MAG>4.0" | awk -F'>' '{if ( $1 > $2 ) print 1 ;else print 0 }'`   
   if [ $TEST -eq 1 ];then
    continue
   fi
   echo "${STR:75:2}:${STR:77:2}:${STR:79:4} ${STR:83:3}:${STR:86:2}:${STR:88:2}" 
  done > lib/catalogs/brightbright_star_catalog_radeconly.txt
 else
  echo "ERROR in $0 while downloading/unpacking the Bright Star Catalogue" >&2
  exit 1
 fi
#can't have output here as it goes straight to the transient candidates list
#else
# echo "The Bright Star Catalogue copy looks good"
fi

# Check if there is a copy of Tycho-2
TYCHO_PATH=lib/catalogs/tycho2
# Test for exotic Tycho-2 corruption scenarios
# (I use the hardcoded path instead of TYCHO_PATH on purpose)
#
# Test if a path is a broken symbolic link
if [ -L "lib/catalogs/tycho2" ] && [ ! -e "lib/catalogs/tycho2" ] ;then
 rm -f "lib/catalogs/tycho2"
fi
# Test if a path is a file
if [ -f "lib/catalogs/tycho2" ] ;then
 rm -f "lib/catalogs/tycho2"
fi
# Test if a path is an empty directory
if [ -d "lib/catalogs/tycho2" ] && [ -z "$(ls -A "lib/catalogs/tycho2")" ] ;then
 rm -rf "lib/catalogs/tycho2"
fi
#
if [ ! -f "$TYCHO_PATH/tyc2.dat.00" ];then
 echo "No local copy of Tycho-2 found (no $TYCHO_PATH/tyc2.dat.00)" >&2
 # Check if there is a local copy of Tycho-2 in the top directory
 if [ -s ../tycho2/tyc2.dat.19 ];then
  echo "Found nonempty ../tycho2/tyc2.dat.19
  ln -s ../tycho2 $TYCHO_PATH" >&2
  #ln -s `readlink -f ../tycho2` $TYCHO_PATH
  ln -s $(vastrealpath ../tycho2) "$TYCHO_PATH"
 else
  #
  echo "Tycho-2 catalog was not found at $TYCHO_PATH -- will try to download it" >&2
  if [ ! -d "$TYCHO_PATH" ];then
   mkdir "$TYCHO_PATH" || exit 1
  fi
  # Test if a path is a writable directory
  if [ ! -d "$TYCHO_PATH" ] || [ ! -w "$TYCHO_PATH" ];then
   echo "ERROR in $0: $TYCHO_PATH is not a writable directory!" >&2
   exit 1
  fi
  #
  cd "$TYCHO_PATH" || exit 1
  # Remove unpacked files of any incomplete copy of Tycho-2. Partial .gz
  # downloads are deliberately kept: get_tycho2_from_scan_with_curl resumes
  # them from the first mirror that answers (and discards them if they fail
  # the gzip integrity test or have to come from another mirror).
  for i in tyc2.dat.?? ;do
   if [ -f "$i" ];then
    rm -f "$i"
   fi
  done
  #
  # wget instead of curl !!!
  # No $VAST_CURL_PROXY support here!
  #wget -nH --cut-dirs=4 --no-parent -r -l0 -c -A 'ReadMe,*.gz,robots.txt' "http://scan.sai.msu.ru/~kirx/data/tycho2/"
  if ! get_tycho2_from_scan_with_curl ; then
   echo "ERROR in $0: failed to download the Tycho-2 catalog from any of its mirrors" >&2
   cd "$VASTDIR" || exit 1
   exit 1
  fi
  echo "Download complete. Unpacking..." >&2
  for i in tyc2.dat.*gz ;do
   # handle a very special case: `basename $i .gz` is a broken symlink
   if [ -L `basename $i .gz` ];then
    # if this is a symlink
    if [ ! -e `basename $i .gz` ];then
     # if it is broken
     rm -f `basename $i .gz`
     # remove that symlink
    fi
   fi
   #
   gunzip "$i"
  done
  cd "$VASTDIR" || exit 1
 fi # if [ -s ../tycho2/tyc2.dat.19 ];then 
fi
# Check if Tycho-2 copy looks healthy
for i in 00 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19; do
 if [ ! -f "$TYCHO_PATH"/tyc2.dat."$i" ];then
  echo "ERROR in $0 while checking Tycho-2 copy: file $TYCHO_PATH/tyc2.dat.$i is not found" >&2
  exit 1
 fi
 if [ ! -s "$TYCHO_PATH"/tyc2.dat."$i" ];then
  echo "ERROR in $0 while checking Tycho-2 copy: file $TYCHO_PATH/tyc2.dat.$i is empty" >&2
  exit 1
 fi
done
#can't have output here as it goes straight to the transient candidates list
#echo "Tycho-2 copy looks healthy"
# Just to be sure we are at the top level dir
cd "$VASTDIR" || exit 1
if [ ! -s lib/catalogs/list_of_bright_stars_from_tycho2.txt ];then
 # Create a list of stars brighter than mag 9.1 for filtering transient candidates
 # also in 
 lib/catalogs/create_tycho2_list_of_bright_stars_to_exclude_from_transient_search 9.1
 if [ $? -ne 0 ];then
  echo "ERROR in $0: non-zero exit code from running 'lib/catalogs/create_tycho2_list_of_bright_stars_to_exclude_from_transient_search 9.1'" >&2
  exit 1
 fi
 if [ ! -s lib/catalogs/list_of_bright_stars_from_tycho2.txt ];then
  echo "ERROR in $0: lib/catalogs/list_of_bright_stars_from_tycho2.txt is empty" >&2
  exit 1
 fi
fi
#can't have output here as it goes straight to the transient candidates list
#echo "The Tycho-2 list of bright stars looks good"

# A catalog we could neither update nor find already installed is reported here,
# at the very end, rather than where it happened: the loop above deliberately
# carries on so that one unreachable source cannot cost us the other three, and
# the Bright Star Catalogue and Tycho-2 above are installed either way. The
# caller still sees a non-zero exit code, which is what it acts on.
if [ "$CATALOG_UPDATE_HARD_FAILURE" -ne 0 ] 2>/dev/null ;then
 echo "ERROR: one or more required catalogs are missing and could not be downloaded - see the messages above" >&2
 exit 1
fi

exit 0
