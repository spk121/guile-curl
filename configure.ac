# Process this file with autoconf to produce a configure script

# Copyright 2001, 2013, 2014, 2016, 2017, 2019, 2021, 2025, 2026 Michael L Gran

# This file is part of guile-curl.

# guile-curl is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.

# guile-curl is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.

# You should have received a copy of the GNU General Public License
# along with guile-curl.  If not, see <http://www.gnu.org/licenses/>.

##################
# Package info
AC_PREREQ([2.71])
AC_INIT([guile_curl],[1.1.0],[spk121@yahoo.com])
AC_CONFIG_AUX_DIR([build-aux])
AM_INIT_AUTOMAKE([subdir-objects -Wall foreign])
PKG_PROG_PKG_CONFIG
AC_PROG_CC
AC_CONFIG_SRCDIR([src/main.c])
AC_CONFIG_HEADERS([config.h])
AC_CONFIG_MACRO_DIR([m4])

##################
# Set some version constants
# The package version above (MAJOR.MINOR.MICRO, semantic versioning)
# and the shared library's libtool version below are independent.
#
# LIBGUILE_CURL_INTERFACE is libtool's CURRENT:REVISION:AGE.  Before a
# release, update it following libtool's rules:
#  - If the library's source changed at all, increment REVISION.
#  - If any interface was added, removed or changed, increment CURRENT
#    and set REVISION to 0.
#  - If any interface was added, increment AGE.
#  - If any interface was removed or changed incompatibly, set AGE to 0.
# CURRENT - AGE is the major number in the library's file name
# (libguile-curl.so.MAJOR).
#
# 1.0.0 is 3:0:0 (was 2:2:0): interfaces were removed (the httppost
# conversion functions and the CURLOPT_HTTPPOST binding) and added.
# 1.0.1 is 3:1:0: the library's source changed (empty blob options) but
# no interface did.  (The restored httppost option is defined in the
# Scheme module.)
# 1.0.2 is 3:1:0: only tests changed
# 1.1.0 is 4:0:0: added version functions modified handle_post_t
LIBGUILE_CURL_INTERFACE="4:0:0"
AC_SUBST([LIBGUILE_CURL_INTERFACE])

##################
# Check for Programs
AC_CANONICAL_HOST
AM_PROG_AR
LT_INIT([disable-fast-install win32-dll disable-static shared])


##################
# Initial guess of platform specific options

AS_CASE([$host_os],
        [mingw*], [building_dll=yes;dll_version_info=no],
        [cygwin*], [building_dll=yes;dll_version_info=no],
        [pw32*], [building_dll=yes;dll_version_info=yes],
        [cegcc*], [building_dll=yes;dll_version_info=yes],
        [building_dll=no;dll_version_info=yes])

AM_CONDITIONAL([BUILDING_DLL], [test "$building_dll" = yes])
AM_CONDITIONAL([DLL_VERSION_INFO], [test "$dll_version_info" = yes])

##################
# Check for libraries
dnl libcurl 7.76.0 is the oldest release that declares every libcurl
dnl symbol used without a guard in src/ (the newest is CURLINFO_REFERER).
PKG_CHECK_MODULES(CURL, [libcurl >= 7.76.0])
GUILE_PKG([3.0 2.2])
GUILE_PROGS
dnl Guile's GUILE_FLAGS macro (m4/guile.m4) calls AC_LIB_LINKFLAGS_FROM_LIBS,
dnl which comes from gettext's lib-link.m4.  guile-curl does not use gettext
dnl itself, but gettext must be installed to bootstrap from the repository.
m4_ifndef([AC_LIB_LINKFLAGS_FROM_LIBS],
          [m4_fatal([AC_LIB_LINKFLAGS_FROM_LIBS is undefined.  Guile's guile.m4 requires gettext's lib-link.m4: install gettext (or autopoint) and rerun ./bootstrap.])])
GUILE_FLAGS
GUILE_SITE_DIR

AC_ARG_WITH([gnu-filesystem-hierarchy],
            [AS_HELP_STRING([--with-gnu-filesystem-hierarchy],
                            [Strictly follow GNU Filesystem Hierarchy when installing, instead of querying Guile to discover the install directories that it expects.  This is the default when --prefix, --exec-prefix, --libdir, --datarootdir or --datadir is given; --without-gnu-filesystem-hierarchy installs in Guile's directories anyway.])],
            [AS_CASE(["$withval"],
                     [yes|no], [],
                     [AC_MSG_ERROR([bad value $withval for --with-gnu-filesystem-hierarchy])])],
            [with_gnu_filesystem_hierarchy=auto])

dnl Installation directories for the Scheme module (.scm), its compiled
dnl form (.go) and the extension library.  Makefile.am uses these.
dnl
dnl When no installation directory is given, they are the directories
dnl this Guile reports, so that it finds guile-curl without any setup.
dnl When --prefix or another option they derive from is given, or with
dnl --with-gnu-filesystem-hierarchy, they follow the GNU directory
dnl variables (${datadir}, ${libdir} and so ${prefix}), as users of
dnl --prefix expect.  A directory that Guile does not report falls back
dnl to the GNU one.
dnl
dnl An option counts as given when its variable differs from Autoconf's
dnl default; prefix and exec_prefix stay NONE until AC_OUTPUT.
AS_IF([test "x$with_gnu_filesystem_hierarchy" = xauto],
      [guile_curl_dir_options=
       test "x$prefix" != xNONE &&
         guile_curl_dir_options="$guile_curl_dir_options --prefix"
       test "x$exec_prefix" != xNONE &&
         guile_curl_dir_options="$guile_curl_dir_options --exec-prefix"
       test "x$libdir" != 'x${exec_prefix}/lib' &&
         guile_curl_dir_options="$guile_curl_dir_options --libdir"
       test "x$datarootdir" != 'x${prefix}/share' &&
         guile_curl_dir_options="$guile_curl_dir_options --datarootdir"
       test "x$datadir" != 'x${datarootdir}' &&
         guile_curl_dir_options="$guile_curl_dir_options --datadir"
       AS_IF([test "x$guile_curl_dir_options" != x],
             [with_gnu_filesystem_hierarchy=yes
              AC_MSG_NOTICE([Following the GNU directory layout, because of:$guile_curl_dir_options])],
             [with_gnu_filesystem_hierarchy=no])])

gnu_guilemoduledir="${datadir}/guile/site/$GUILE_EFFECTIVE_VERSION"
gnu_guileobjectdir="${libdir}/guile/$GUILE_EFFECTIVE_VERSION/site-ccache"
gnu_guileextensiondir="${libdir}/guile/$GUILE_EFFECTIVE_VERSION/extensions"
AS_IF([test "x$with_gnu_filesystem_hierarchy" = xyes],
      [guilemoduledir=$gnu_guilemoduledir
       guileobjectdir=$gnu_guileobjectdir
       guileextensiondir=$gnu_guileextensiondir],
      [guilemoduledir=${GUILE_SITE:-$gnu_guilemoduledir}
       guileobjectdir=${GUILE_SITE_CCACHE:-$gnu_guileobjectdir}
       guileextensiondir=${GUILE_EXTENSION:-$gnu_guileextensiondir}])
AC_SUBST([guilemoduledir])
AC_SUBST([guileobjectdir])
AC_SUBST([guileextensiondir])

AC_ARG_ENABLE([guild],
              [AS_HELP_STRING([--disable-guild],
                              [don't compile guile sources])],
              [AS_CASE(["${enableval}"],
                       [yes], [guild=true],
                       [no], [guild=false],
                       [AC_MSG_ERROR([bad value ${enableval} for --enable-guild])])],
              [guild=true])
AM_CONDITIONAL([GUILD], [test x$guild = xtrue])


##################
# Check for header files

tmp_CPPFLAGS="$CPPFLAGS"
CPPFLAGS="$CPPFLAGS $CURL_CFLAGS $GUILE_CFLAGS"
AC_CHECK_HEADER([curl/curl.h], ,
                [AC_MSG_ERROR([<curl.h> was not found])])
AC_CHECK_HEADERS([libguile.h], ,
                 [AC_MSG_ERROR([<libguile.h> was not found])])
CPPFLAGS="$tmp_CPPFLAGS"

##################
# Check for types, structures, compiler characteristics

dnl The error state behind curl-error-code and curl-error-string is kept
dnl per thread.  Guile's own SCM_THREAD_LOCAL cannot be used for it: it
dnl is empty when Guile was built without thread-local storage, as
dnl FreeBSD's Guile package is, and the state would then be shared by
dnl all threads.  It is plain C data, so a thread-local variable of
dnl guile-curl's own is safe whatever Guile chose.  thread_local, a
dnl keyword in C23, is preferred to C11's _Thread_local, which C23
dnl deprecates; __thread is GCC's older extension.
AC_CACHE_CHECK([for a thread-local storage class],
  [guile_curl_cv_thread_local],
  [guile_curl_cv_thread_local=none
   for keyword in thread_local _Thread_local __thread; do
     AC_LINK_IFELSE(
       [AC_LANG_PROGRAM([[static $keyword int x; int *f (void) { return &x; }]],
                        [[return *f ();]])],
       [guile_curl_cv_thread_local=$keyword; break])
   done])
AS_IF([test "x$guile_curl_cv_thread_local" != xnone],
      [AC_DEFINE_UNQUOTED([GUILE_CURL_THREAD_LOCAL],
                          [$guile_curl_cv_thread_local],
                          [Define to the keyword for thread-local variables.])],
      [AC_DEFINE([GUILE_CURL_THREAD_LOCAL], [],
                 [Define to the keyword for thread-local variables.])
       AC_MSG_WARN([no thread-local storage: curl-error-code and curl-error-string will be shared by all threads])])

dnl Hardening flags for --enable-hardening.  Each one is used only if the
dnl compiler accepts it.  They do not include optimization or debugging
dnl flags, which are left to CFLAGS.
m4_define([compiler_flags_common],[ dnl
 -D_FORTIFY_SOURCE=2 dnl
 -pipe dnl
 -grecord-gcc-switches dnl
 -Wall dnl
 -Werror=format-security dnl
 -Werror=implicit-function-declaration dnl
 -Werror=shadow dnl
 -fno-omit-frame-pointer dnl
 -fasynchronous-unwind-tables dnl
 -fexceptions dnl
 -fvar-tracking dnl
 -fstack-protector-strong dnl
 -fstack-clash-protection dnl
 -fcf-protection dnl
 -fplugin=annobin dnl
 -Wsuggest-attribute=format dnl
 -Wsuggest-attribute=malloc dnl
 -Wsuggest-attribute=noreturn dnl
 -Wsuggest-attribute=pure dnl
 -fdiagnostics-color=auto dnl
])

AC_ARG_ENABLE([hardening],
              [AS_HELP_STRING([--enable-hardening],
                              [compile with common hardening flags])])
AS_IF([test "x$enable_hardening" = xyes],
      [CC_CHECK_CFLAGS_APPEND([compiler_flags_common])
       # Linker flags go in LDFLAGS, so that they are used only when
       # linking.
       for flag in -Wl,--dynamic-list-data -Wl,-z,defs -Wl,-z,now -Wl,-z,relro; do
         AC_MSG_CHECKING([if $CC supports $flag when linking])
         hardening_save_LDFLAGS=$LDFLAGS
         LDFLAGS="$LDFLAGS $flag"
         AC_LINK_IFELSE([AC_LANG_PROGRAM([], [])],
                        [AC_MSG_RESULT([yes])],
                        [AC_MSG_RESULT([no])
                         LDFLAGS=$hardening_save_LDFLAGS])
       done])

##################
# Check for library functions

dnl pwrite is needed for curl-easy-perform-to-fd with an offset.
AC_CHECK_FUNCS([pwrite])

##################
# Check for system services

##################
#  Output
AC_CONFIG_FILES([Makefile])
AC_OUTPUT

dnl Warn if the module, its compiled form or the extension will not be
dnl installed where this Guile looks for them.  The installation
dnl directories refer to ${prefix} and so on, so expand them first, as
dnl make install will.
guile_curl_expand_dir ()
{
  guile_curl_save_prefix=$prefix
  guile_curl_save_exec_prefix=$exec_prefix
  test "x$prefix" = xNONE && prefix=$ac_default_prefix
  test "x$exec_prefix" = xNONE && exec_prefix=$prefix
  guile_curl_dir=$1
  # Expand until nothing changes; a literal '$' in a directory name
  # (such as --prefix='/tmp/$') is left as it is.
  while :; do
    case $guile_curl_dir in
      *'$'*)
        guile_curl_prev=$guile_curl_dir
        eval "guile_curl_dir=\"$guile_curl_dir\""
        test "x$guile_curl_dir" = "x$guile_curl_prev" && break
        ;;
      *) break ;;
    esac
  done
  prefix=$guile_curl_save_prefix
  exec_prefix=$guile_curl_save_exec_prefix
  echo "$guile_curl_dir"
}

# guile_curl_check_dir WHAT DIR GUILE-DIR ENV-VARIABLE
guile_curl_check_dir ()
{
  if test "x$3" != "x"; then
    guile_curl_expanded=`guile_curl_expand_dir "$2"`
    if test "x$guile_curl_expanded" != "x$3"; then
      AC_MSG_WARN([The $1 will be installed in $guile_curl_expanded, but this Guile looks for them in $3.  You may need to add that directory to $4.])
    fi
  fi
}

guile_curl_moduledir_expanded=`guile_curl_expand_dir "$guilemoduledir"`
guile_curl_objectdir_expanded=`guile_curl_expand_dir "$guileobjectdir"`
guile_curl_extensiondir_expanded=`guile_curl_expand_dir "$guileextensiondir"`
AC_MSG_NOTICE([The Guile module will be installed in $guile_curl_moduledir_expanded])
AC_MSG_NOTICE([The compiled Guile module will be installed in $guile_curl_objectdir_expanded])
AC_MSG_NOTICE([The Guile extension will be installed in $guile_curl_extensiondir_expanded])

guile_curl_check_dir "Guile modules" "$guilemoduledir" "$GUILE_SITE" GUILE_LOAD_PATH
guile_curl_check_dir "compiled Guile modules" "$guileobjectdir" "$GUILE_SITE_CCACHE" GUILE_LOAD_COMPILED_PATH
guile_curl_check_dir "Guile extensions" "$guileextensiondir" "$GUILE_EXTENSION" GUILE_EXTENSIONS_PATH
