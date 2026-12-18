#!/usr/bin/env bash
#
# This shell script is needed to correctly compile pgplot-related programs on stupid Ubuntu where,
# by some strange reason, pgplot-related programs segfault if compiled directly using make...
#
# This script is intended to be started automatically from the Makefile
#

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

# For compatibility with BSD Make:
# if the script is called by GNU Make MFLAGS="-w" will be set that confuses BSD Make.
export MAKEFLAGS=""
export MFLAGS=""
#

# The bundled CFITSIO and the tools built from its utilities/ directory must see only the
# bundled headers. gcc searches C_INCLUDE_PATH like -isystem, and an empty element there
# (a trailing ':' as in 'C_INCLUDE_PATH=/home/user/include:') stands for the current
# directory. gcc then drops -I. and -I$LIBRARY_SOURCE (the same directory) as duplicates
# of a system directory, so utilities/*.c picked up an older fitsio.h from the user's
# directory: fitscopy, fpack and funpack were built against the wrong CFITSIO_SONAME and
# failed on every file with 'Mismatch in the CFITSIO_SONAME value', and testprog crashed.
unset C_INCLUDE_PATH CPATH

VAST_DIR=$PWD
TARGET_DIR=$VAST_DIR/lib
# When upgrading CFITSIO, carry over the source fixes marked 'VaST:'
# (grep -rn 'VaST:' src/cfitsio-*) unless the new release has them:
# imcompress.c - CFITSIO 4.8.0 cannot compress a floating-point image with the default
#  dithering seed ('invalid ZDITHER0 value in file'): the seed range check in
#  imcomp_get_compressed_image_par() is moved to imcomp_decompress_tile()
#LIBRARY_SOURCE=$VAST_DIR/src/cfitsio-4.6.4
LIBRARY_SOURCE=$VAST_DIR/src/cfitsio-4.8.0
FITSVERIFY_SOURCE=$LIBRARY_SOURCE/utilities/

echo " "
echo -e "Starting script \033[01;32m$0 $1\033[00m"

if [ "$1" = "clean" ];then
 echo -e "\033[01;34mRemoving the local copy of CFITSIO library\033[00m"
 cd $LIBRARY_SOURCE || exit 1
 make clean
 make distclean
 rm -f *.pdf *.ps
 #
 if [ -f $VAST_DIR/util/listhead ];then
  rm -f $VAST_DIR/util/listhead
 fi
 #
 if [ -f $VAST_DIR/util/modhead ];then
  rm -f $VAST_DIR/util/modhead
 fi
 #
 if [ -f $VAST_DIR/util/imarith ];then
  rm -f $VAST_DIR/util/imarith
 fi
 #
 echo "Script $0 is done."
 echo " "
 exit
fi

C_COMPILER=$(lib/find_gcc_compiler.sh)

echo -e "\033[01;34mTesting zlib availability\033[00m"

# Test which zlib library to use
ZLIB_LIBS=$(lib/check_zlib.sh)
ZLIB_TEST_RESULT=$?

# The bundled lib/libz.a goes with its own header files (lib/include/zlib.h): for it
# lib/check_zlib.sh --cflags prints the -I option pointing to them. It prints nothing when
# the system zlib had to be selected because the bundled one could not be built.
ZLIB_CFLAGS=""
if [ $ZLIB_TEST_RESULT -eq 0 ]; then
 echo "Found working zlib: $ZLIB_LIBS"
 CFITSIO_ZLIB_CONFIG=""  # Enable zlib support (default)
 ZLIB_CFLAGS=$(lib/check_zlib.sh --cflags)
 if [ -n "$ZLIB_CFLAGS" ];then
  echo "Using the header files of the bundled zlib: $ZLIB_CFLAGS"
 else
  echo "Using the system zlib.h"
 fi
else
 echo "No working zlib found, disabling zlib support in CFITSIO"
 ZLIB_LIBS=""
 CFITSIO_ZLIB_CONFIG="--disable-zlib"
fi

echo -e "\033[01;34mCompiling CFITSIO library\033[00m"
echo "Using C compiler: $C_COMPILER"

# Get optimization flags consistent with VaST build (without LTO due to CFITSIO compatibility issues)
OPTIMIZATION_CFLAGS=$($VAST_DIR/lib/get_optimization_cflags.sh nolto)
echo "Using optimization flags: $OPTIMIZATION_CFLAGS"

COMPILATION_ERROR=0

# Compile the library with optimization flags
cd $LIBRARY_SOURCE || exit 1
make clean
if [ -n "$ZLIB_CFLAGS" ];then
 # The CFITSIO configure script looks for the zlib library with -lz and the CFITSIO sources
 # include zlib.h: point both to the bundled zlib, otherwise they pick up the system one
 # (or fail on a system that has no zlib development package)
 CFLAGS="$OPTIMIZATION_CFLAGS" CPPFLAGS="$CPPFLAGS $ZLIB_CFLAGS" LDFLAGS="$LDFLAGS -L$TARGET_DIR" ./configure --prefix="$TARGET_DIR" --disable-curl --disable-shared --enable-static $CFITSIO_ZLIB_CONFIG
else
 CFLAGS="$OPTIMIZATION_CFLAGS" ./configure --prefix="$TARGET_DIR" --disable-curl --disable-shared --enable-static $CFITSIO_ZLIB_CONFIG
fi
if [ $? -ne 0 ];then
 COMPILATION_ERROR=1
fi
if [ $COMPILATION_ERROR -eq 0 ];then
 make -j9
 if [ $? -ne 0 ];then
  COMPILATION_ERROR=1
 fi
fi

if [ ! -f .libs/libcfitsio.a ];then
 echo "ERROR: no .libs/libcfitsio.a"
 COMPILATION_ERROR=1
elif [ ! -s .libs/libcfitsio.a ];then
 echo "ERROR: empty .libs/libcfitsio.a"
 COMPILATION_ERROR=1
fi

if [ $COMPILATION_ERROR -eq 0 ];then
 cp -v .libs/libcfitsio.a "$TARGET_DIR"
 if [ $? -ne 0 ];then
  echo "ERROR: copying .libs/libcfitsio.a to $TARGET_DIR"
  COMPILATION_ERROR=1
 fi
fi

if [ $COMPILATION_ERROR -eq 0 ];then
 # we want 'splint' tool to ignore fitsio.h
 echo "#ifndef S_SPLINT_S" > $VAST_DIR/src/fitsio.h
 cat fitsio.h >> $VAST_DIR/src/fitsio.h
 echo "#endif" >> $VAST_DIR/src/fitsio.h
 cp -v -f longnam.h $VAST_DIR/src
fi

if [ $ZLIB_TEST_RESULT -eq 0 ];then

 echo "Compiling fitscopy..."

 # moved down to make sure fitscopy is statically linked
 if [ $COMPILATION_ERROR -eq 0 ];then
  $C_COMPILER $OPTIMIZATION_CFLAGS -o ../../util/fitscopy utilities/fitscopy.c -I$LIBRARY_SOURCE "$TARGET_DIR"/libcfitsio.a $ZLIB_LIBS -lm
  if [ $? -ne 0 ];then
   echo "ERROR compiling fitscopy" 1>&2
   COMPILATION_ERROR=1
  fi
 fi


 # Compile funpack.c
 echo "Compiling funpack..."
 if [ $COMPILATION_ERROR -eq 0 ];then
  $C_COMPILER $OPTIMIZATION_CFLAGS -c -o fpackutil.o utilities/fpackutil.c -I$LIBRARY_SOURCE $ZLIB_CFLAGS
  if [ $? -ne 0 ];then
   echo "ERROR compiling fpackutil.o" 1>&2
   COMPILATION_ERROR=1
  fi
  $C_COMPILER $OPTIMIZATION_CFLAGS -c -o funpack.o utilities/funpack.c -I$LIBRARY_SOURCE
  if [ $? -ne 0 ];then
   echo "ERROR compiling funpack.o" 1>&2
   COMPILATION_ERROR=1
  fi
  $C_COMPILER $OPTIMIZATION_CFLAGS -o ../../util/funpack funpack.o fpackutil.o "$TARGET_DIR"/libcfitsio.a $ZLIB_LIBS -lm
  if [ $? -ne 0 ];then
   echo "ERROR compiling funpack" 1>&2
   COMPILATION_ERROR=1
  fi
 fi

 # Compile fpack.c
 echo "Compiling fpack..."
 if [ $COMPILATION_ERROR -eq 0 ];then
  $C_COMPILER $OPTIMIZATION_CFLAGS -c -o fpackutil.o utilities/fpackutil.c -I$LIBRARY_SOURCE $ZLIB_CFLAGS
  if [ $? -ne 0 ];then
   echo "ERROR compiling fpackutil.o" 1>&2
   COMPILATION_ERROR=1
  fi
  $C_COMPILER $OPTIMIZATION_CFLAGS -c -o fpack.o utilities/fpack.c -I$LIBRARY_SOURCE
  if [ $? -ne 0 ];then
   echo "ERROR compiling fpack.o" 1>&2
   COMPILATION_ERROR=1
  fi
  $C_COMPILER $OPTIMIZATION_CFLAGS -o ../../util/fpack fpack.o fpackutil.o "$TARGET_DIR"/libcfitsio.a $ZLIB_LIBS -lm
  if [ $? -ne 0 ];then
   echo "ERROR compiling fpack" 1>&2
   COMPILATION_ERROR=1
  fi
 fi

fi # if [ $ZLIB_TEST_RESULT -eq 0 ];then

echo "Do make clean"

if [ $COMPILATION_ERROR -eq 0 ];then
 make clean
fi

echo "Back to $VAST_DIR"

cd $VAST_DIR || exit 1


if [ $ZLIB_TEST_RESULT -eq 0 ];then

 echo "Compile fitsverify..."

 # Compile FITSVERIFY - A FITS File Format-Verification Tool
 if [ $COMPILATION_ERROR -eq 0 ];then
  cd $FITSVERIFY_SOURCE || exit 1
  $C_COMPILER $OPTIMIZATION_CFLAGS -o "$TARGET_DIR"/fitsverify ftverify.c fvrf_data.c fvrf_file.c fvrf_head.c fvrf_key.c fvrf_misc.c -DSTANDALONE -I$LIBRARY_SOURCE -L"$TARGET_DIR" "$TARGET_DIR"/libcfitsio.a $ZLIB_LIBS -lm
  if [ $? -ne 0 ];then
   echo "ERROR compiling fitsverify" 1>&2
   COMPILATION_ERROR=1
  fi
  cd $VAST_DIR || exit 1
 fi

 # Compile listhead
 if [ $COMPILATION_ERROR -eq 0 ];then
  $C_COMPILER $OPTIMIZATION_CFLAGS -o util/listhead src/listhead.c "$TARGET_DIR"/libcfitsio.a $ZLIB_LIBS -lm
  if [ $? -ne 0 ];then
   echo "ERROR compiling listhead" 1>&2
   COMPILATION_ERROR=1
  fi
 fi

 # Compile modhead
 if [ $COMPILATION_ERROR -eq 0 ];then
  $C_COMPILER $OPTIMIZATION_CFLAGS -o util/modhead src/modhead.c "$TARGET_DIR"/libcfitsio.a $ZLIB_LIBS -lm
  if [ $? -ne 0 ];then
   echo "ERROR compiling modhead" 1>&2
   COMPILATION_ERROR=1
  fi
 fi

 # Compile imarith
 if [ $COMPILATION_ERROR -eq 0 ];then
  $C_COMPILER $OPTIMIZATION_CFLAGS -o util/imarith src/imarith.c "$TARGET_DIR"/libcfitsio.a $ZLIB_LIBS -lm
  if [ $? -ne 0 ];then
   echo "ERROR compiling imarith" 1>&2
   COMPILATION_ERROR=1
  fi
 fi

fi # if [ $ZLIB_TEST_RESULT -eq 0 ];then

# Test if executable files were actually created?
if [ $COMPILATION_ERROR -eq 0 ];then
echo -n "Checking library files:   "
 for TEST_FILE in "$TARGET_DIR"/libcfitsio.a ;do
  echo -n "$TEST_FILE - "
  if [ ! -f $TEST_FILE ];then
   COMPILATION_ERROR=1
   echo -ne "\033[01;31mERROR\033[00m,   "
  else
   echo -ne "\033[01;32mOK\033[00m,   "
  fi
 done
 echo "done!"
fi
if [ $ZLIB_TEST_RESULT -eq 0 ];then
 if [ $COMPILATION_ERROR -eq 0 ];then
 echo -n "Checking library tools:   "
  for TEST_FILE in "$TARGET_DIR"/fitsverify util/listhead util/modhead util/imarith util/fitscopy util/funpack util/fpack ;do
   echo -n "$TEST_FILE - "
   if [ ! -f $TEST_FILE ];then
    COMPILATION_ERROR=1
    echo -ne "\033[01;31mERROR\033[00m,   "
   else
    echo -ne "\033[01;32mOK\033[00m,   "
   fi
  done
  echo "done!"
 fi
fi # if [ $ZLIB_TEST_RESULT -eq 0 ];then

echo "INFO: ZLIB_TEST_RESULT= $ZLIB_TEST_RESULT"

if [ $COMPILATION_ERROR -eq 1 ];then
 echo -e "\033[01;31mCOMPILATION ERROR\033[00m"
 exit 1
fi

# Run lightweight tests to verify the library is working
echo -e "\033[01;34mRunning CFITSIO library tests\033[00m"

if [ $ZLIB_TEST_RESULT -eq 0 ];then
 # Sanity check: verify tools run and produce expected output
 echo -n "Sanity check tools: "
 for TOOL_TO_TEST in "$TARGET_DIR"/fitsverify util/listhead util/modhead util/fitscopy ;do
  TOOL_OUTPUT=$("$TOOL_TO_TEST" 2>&1 || true)
  if echo "$TOOL_OUTPUT" | grep -q -i "usage"; then
   echo -n "$(basename "$TOOL_TO_TEST") OK, "
  else
   echo -e "\n\033[01;31mERROR: $(basename "$TOOL_TO_TEST") did not produce expected output\033[00m"
   COMPILATION_ERROR=1
  fi
 done
 echo "done!"
fi

# Compile and run CFITSIO testprog for comprehensive library test
if [ $COMPILATION_ERROR -eq 0 ];then
 echo "Compiling CFITSIO testprog..."
 cd "$LIBRARY_SOURCE" || exit 1
 $C_COMPILER $OPTIMIZATION_CFLAGS -o testprog utilities/testprog.c -I. "$TARGET_DIR"/libcfitsio.a $ZLIB_LIBS -lm 2>/dev/null
 if [ $? -eq 0 ] && [ -x testprog ]; then
  echo "Running CFITSIO testprog (comprehensive library test)..."
  ./testprog > testprog_output.log 2>&1
  TESTPROG_STATUS=$?
  if [ $TESTPROG_STATUS -eq 0 ];then
   echo -e "CFITSIO testprog: \033[01;32mPASSED\033[00m"
  else
   echo -e "CFITSIO testprog: \033[01;31mFAILED (exit code $TESTPROG_STATUS)\033[00m"
   echo "Last 20 lines of testprog output:"
   tail -20 testprog_output.log
   COMPILATION_ERROR=1
  fi
  # Cleanup test files
  rm -f testprog testprog_output.log testprog.fit
 else
  echo "WARNING: Could not compile testprog (non-fatal)"
 fi
 cd "$VAST_DIR" || exit 1
fi

if [ $COMPILATION_ERROR -eq 1 ];then
 echo -e "\033[01;31mCFITSIO TEST ERROR\033[00m"
 exit 1
fi

echo -e "\033[01;34mFinished compiling CFITSIO library \033[00m"
echo " "
