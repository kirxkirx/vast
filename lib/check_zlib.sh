#!/usr/bin/env bash
#
# Find the zlib that VaST should be built with.
#
# The bundled zlib is used whenever lib/compile_zlib.sh managed to build it: the static
# library lib/libz.a together with its own header files lib/include/zlib.h and
# lib/include/zconf.h. The system zlib (-lz and the system zlib.h) is only a fallback for
# the case when the bundled one could not be built. The library of one is not combined
# with the header files of the other.
#
# Without arguments the script prints what has to be added to the link command:
# the full path to lib/libz.a or -lz. The exit code is 1 if no working zlib is found.
#
# With the argument --cflags the script prints the compiler option needed to find the
# header files of the selected zlib: -I/path/to/vast/lib/include for the bundled zlib,
# nothing for the system one.
#

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

VAST_DIR=$PWD
TARGET_DIR=$VAST_DIR/lib
CC=$(lib/find_gcc_compiler.sh)

# Check if a test program calling a zlib function can be compiled and linked
# $1 - what to add to the link command
# $2 - 'with_system_header' to include the system zlib.h in the test program,
#      anything else to declare the zlib function in the test program itself
test_zlib_link() {
    local ZLIB_LINK="$1"
    local TEST_ID="zlibtest_$$_$(date +%s)_$RANDOM"
    local TEST_C_FILE="${TEST_ID}.c"
    local TEST_EXE_FILE="${TEST_ID}"

    # Create a simple test program
    if [ "$2" = "with_system_header" ];then
        echo '#include <zlib.h>
int main() { compress(0,0,0,0); return 0; }' > "$TEST_C_FILE"
    else
        # No header file is needed to find out if the library can be linked
        echo 'int compress(unsigned char *dest, unsigned long *destLen, const unsigned char *source, unsigned long sourceLen);
int main() { compress(0,0,0,0); return 0; }' > "$TEST_C_FILE"
    fi

    # Try to compile and link
    $CC -o "$TEST_EXE_FILE" "$TEST_C_FILE" $ZLIB_LINK &>/dev/null
    local RESULT=$?

    # Clean up
    rm -f "$TEST_C_FILE" "$TEST_EXE_FILE" 2>/dev/null

    return $RESULT
}

# Print the answer: the compiler option if the script was started with --cflags,
# what to add to the link command otherwise
# $1 - what to add to the link command, $2 - compiler option to find zlib.h (may be empty)
print_result() {
    if [ "$REQUESTED_OUTPUT" = "--cflags" ];then
        echo "$2"
    else
        echo "$1"
    fi
}

REQUESTED_OUTPUT="$1"

# The bundled zlib
if [ -f "$TARGET_DIR/libz.a" ]; then
    if test_zlib_link "$TARGET_DIR/libz.a" "no_header"; then
        BUNDLED_ZLIB_INCLUDE_OPTION=""
        if [ -f "$TARGET_DIR/include/zlib.h" ] && [ -f "$TARGET_DIR/include/zconf.h" ];then
            BUNDLED_ZLIB_INCLUDE_OPTION="-I$TARGET_DIR/include"
        elif [ "$REQUESTED_OUTPUT" = "--cflags" ];then
            # lib/libz.a left by a build made before lib/compile_zlib.sh started to install
            # the header files: nothing to print, the compiler will look for the system zlib.h
            echo "WARNING: $TARGET_DIR/libz.a is there, but its header files are not found in $TARGET_DIR/include" >&2
        fi
        print_result "$TARGET_DIR/libz.a" "$BUNDLED_ZLIB_INCLUDE_OPTION"
        exit 0
    fi
fi

# The system zlib: both the library and zlib.h (the zlib development package) are needed
if test_zlib_link "-lz" "with_system_header"; then
    print_result "-lz" ""
    exit 0
fi

# If we get here, neither option worked
echo "ERROR: No working zlib library found!" >&2
exit 1
