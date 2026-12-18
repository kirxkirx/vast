#!/usr/bin/env bash
#
# This script will compile The GNU Scientific Library (GSL) inside the VaST source tree.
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

VAST_DIR=$PWD
TARGET_DIR=$VAST_DIR/lib

# When upgrading WCSTools, remember that VaST uses slightly modified make files
# mv Makefile GNUmakefile
# edit the CC line in GNUmakefile
# add makefile that will run gmake
# REPEAT THE SAME for wcstools-?.?.?/libwcs
# and carry over the source fixes marked 'VaST:' (grep -rn 'VaST:' src/wcstools-*)
# unless the new release has them: libwcs/wcsinit.c PVi_j loop bound;
# libwcs/imgetwcs.c ChangeFITSWCS() NULL header/filename (sky2xy and xy2sky crashed on a
# missing image file and in their command-line WCS mode); xy2sky.c unreadable image file

LIBRARY_SOURCE=$VAST_DIR/src/wcstools-3.9.7

#
#PATH_TO_THIS_SCRIPT=`readlink -f $0`
#PATH_TO_LIB_DIR=`dirname $PATH_TO_THIS_SCRIPT`
#PATH_TO_LIB_DIR=$TARGET_DIR
#

echo " "
echo -e "Starting script \033[01;32m$0 $1\033[00m"


echo -e "\033[01;34mCompiling the local copy of WCSTools\033[00m"
echo "Using C compiler: $C_COMPILER"

cd $LIBRARY_SOURCE
# Remove the old symlink if present
if [ -f find_gcc_compiler.sh ];then
 rm -f find_gcc_compiler.sh
fi
# This symlink is needed by Makefile
ln -s $VAST_DIR/lib/find_gcc_compiler.sh
make clean

# If we are asked to clean the source
if [ "$1" = "clean" ];then
 echo -e "\033[01;34mRemoving the local copy of SExtractor\033[00m"
 #if [ -f $TARGET_DIR/bin/sex ];then
 # rm -f $TARGET_DIR/bin/sex
 #fi
 echo "Script $0 is done."
 echo " "
 exit
fi


# The oputput bin/ dir is needed for compilation
if [ ! -d bin ];then
 mkdir bin
fi

# Somehow -j9 doesnt work with the GNUmakefile hack
#make -j9
make
if [ ! $? ];then

 echo "VaST code version/compiler version/compilation date:"
 for COMPILATION_INFO_FILE in .cc.build .cc.version .cc.date ;do
  if [ -f $COMPILATION_INFO_FILE ];then
   cat $COMPILATION_INFO_FILE
  fi
 done

 echo "
VaST installation problem: an error occurred while compiling WCSTools
This should not have happened! Please report the problem (including the above error messages)
to the VaST developer Kirill Sokolovsky <kirx@kirx.net> by e-mail or 
by creating GitHub issue at https://github.com/kirxkirx/vast

Thank you and sorry for the inconvenience."
 exit 1
fi

# remove debug symbol directories if there are any (Mac OS)
for DIR_TO_REMOVE in bin/*.dSYM ;do
 if [ -d "$DIR_TO_REMOVE" ];then
  rm -rf "$DIR_TO_REMOVE"
 fi
done
#
cp -v bin/* "$TARGET_DIR"/bin/

# Clean the source tree to save space
make clean

# remove the symlink
if [ -f find_gcc_compiler.sh ];then
 rm -f find_gcc_compiler.sh
fi

cd $VAST_DIR

# Test if executable files were actually created?
COMPILATION_ERROR=0
echo -n "Checking library files:   "
for TEST_FILE in $TARGET_DIR/bin/xy2sky ;do
 echo -n "$TEST_FILE - "
 if [ ! -f $TEST_FILE ];then
  COMPILATION_ERROR=1
  echo -ne "\033[01;31mERROR\033[00m,   "
 else
  echo -ne "\033[01;32mOK\033[00m,   "
 fi
done
echo "done!"

if [ $COMPILATION_ERROR -eq 1 ];then
 echo -e "\033[01;31mCOMPILATION ERROR\033[00m"
 exit 1
fi 

echo -e "\033[01;34mFinished compiling WCSTools\033[00m"
echo " "
