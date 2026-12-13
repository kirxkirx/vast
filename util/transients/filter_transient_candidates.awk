# Fast path for the three pre-report cuts in transient_factory_test31.sh.
# Read each lightcurve once. The caller replaces the candidate list only on
# success, so any unsupported input can safely go through the original loops.
#
# VaST lightcurves and candidate lists contain plain text. Use a nonprinting
# record separator to retain newlines, since wc -l in the shell does NOT count
# an unterminated last observation. Reject a second record or a read error.
function read_record(path,    data, extra) {
    if ((getline data < path) < 1 || RT != "" || data !~ /\n$/ ||
        (getline extra < path) != 0 || close(path) != 0)
        exit 2
    return data
}

function read_file(path,    data, check) {
    data = read_record(path)
    if (!tracks_separator) {
        # POSIX awk drops the separator without exposing it in RT. A read
        # with another separator reveals a control byte at the end of a file.
        RS = "\035"
        check = read_record(path)
        RS = "\034"
        if (data != check)
            exit 2
    }
    return data
}

function number(s) {
    # Restrict the fast path to ordinary decimal measurements.
    if (s !~ /^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)$/ || length(s) > 24)
        exit 2
    return s + 0
}

function image_pattern(s) {
    # grep uses basic regexps. In this restricted alphabet '.' is a
    # wildcard in both grep and awk, but '+' is literal only in grep.
    if (s !~ /^[.\/A-Za-z0-9_+-]+$/ || s ~ /^-/)
        exit 2
    gsub(/[+]/, "[+]", s)
    return s
}

function absolute(x) {
    return (x < 0 ? -x : x)
}

function passes(name,    rows, fields, mag, n, i, x, y, inside, seen1, seen2, previous, mean) {
    n = split(read_file(name), rows, "\n") - 1
    if (n < 1)
        exit 2
    inside = 1
    for (i = 1; i <= n; i++) {
        if (rows[i] ~ /[^[:print:]\t]/ || split(rows[i], fields, " ") < 7)
            exit 2
        mag[i] = number(fields[2])
        x = number(fields[4])
        y = number(fields[5])
        # Every observation, including the reference epoch, must be in frame.
        if (!(x > edge && x < width-edge && y > edge && y < height-edge))
            inside = 0
        if (rows[i] ~ image1) seen1 = 1
        if (rows[i] ~ image2) seen2 = 1
    }

    # The discovery pair sets the magnitude limits and short-term scatter.
    # Two reference measurements, when available, must also be consistent.
    # The native list can contain a source seen just once. The shell's
    # tail -n2 then supplies one magnitude and awk uses zero for the missing
    # field. Both epoch-name checks below still apply, including regexp ties.
    previous = (n == 1 ? 0 : mag[n-1])
    mean = (previous + mag[n]) / 2
    if (mean < bright || mean > faint || absolute(previous - mag[n]) > 0.4)
        return 0
    if (n >= 4 && absolute(mag[1] - mag[2]) > 1.0)
        return 0
    # Only the flare cut receives a mean printed by a separate awk process.
    # String conversion reproduces awk's default print format, including
    # its exact-integer case, at the 0.5 mag decision boundary.
    if (n >= 3 && mag[1] - (mean "") < 0.5)
        return 0
    return inside && seen1 && seen2
}

BEGIN {
    if (ARGC != 9 || ARGV[2] !~ /^[0-9]+$/ || ARGV[3] !~ /^[0-9]+$/ ||
        ARGV[4] !~ /^[0-9]+$/)
        exit 2
    width = number(ARGV[2])
    height = number(ARGV[3])
    edge = number(ARGV[4])
    bright = number(ARGV[5])
    faint = number(ARGV[6])
    image1 = image_pattern(ARGV[7])
    image2 = image_pattern(ARGV[8])

    # GNU awk records the separator of this first candidate line in RT.
    if ((getline probe < ARGV[1]) < 1 || close(ARGV[1]) != 0)
        exit 2
    tracks_separator = (RT == "\n")
    RS = "\034"
    count = split(read_file(ARGV[1]), candidates, "\n") - 1
    for (k = 1; k <= count; k++) {
        row = candidates[k]
        if (row ~ /[^[:print:]\t]/ || split(row, candidate, " ") != 8)
            exit 2
        name = candidate[1]
        # grep "$i" | head -n1 returns the first matching row on each
        # occurrence. Decline ambiguous substrings in other columns.
        if (name !~ /^out[0-9]+[.]dat$/ || substr(row, index(row, name) + length(name)) ~ /out[0-9]+.dat/)
            exit 2
        if (!(name in first)) {
            first[name] = row
            keep[name] = passes(name)
        }
        if (keep[name])
            print first[name]
    }
    exit 0
}
