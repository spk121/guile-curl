## Process this file with automake to produce Makefile.in

# Copyright (C) 2011, 2013, 2021 Michael L. Gran

# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.

# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.

# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

ACLOCAL_AMFLAGS = -I m4 --install

#################
#  Directories  #
#################

# guilemoduledir, guileobjectdir and guileextensiondir come from configure.
exampledir = $(datadir)/doc/guile-curl

#################
#   Top Level   #
#################

#################
# Documentation #
#################

info_TEXINFOS = doc/guile-curl.texi
dist_example_DATA = doc/ex_http_simple_get.scm \
	doc/ex_http_simple_get_utf8.scm \
	doc/ex_http_web_response.scm \
	doc/ex_http_mime_post.scm

# In make distcheck, avoid building a doc format that requires TeX.
AM_DISTCHECK_DVI_TARGET = html

# make distcheck installs under its own prefix, so install in the GNU
# directories under that prefix rather than in the ones Guile reports.
# Its --prefix already implies this; say it anyway, in case that
# default changes.
AM_DISTCHECK_CONFIGURE_FLAGS = --with-gnu-filesystem-hierarchy

###################
#  libguile-curl  #
###################

EXTENSION = src/$(EXTENSION_PREFIX)guile-curl$(EXTENSION_EXT)

all-local: $(EXTENSION)

# This archive is never built.  Declaring it makes Automake write the rules
# that compile, track the dependencies of, and distribute the sources.
EXTRA_LIBRARIES = src/libextension.a

src_libextension_a_SOURCES = \
	src/const.c \
	src/type.c \
	src/func.c \
	src/main.c \
	src/visibility.h \
	src/const.h \
	src/type.h \
	src/func.h

src_libextension_a_CFLAGS = \
	$(EXTENSION_CFLAGS) \
	$(CURL_CFLAGS) \
	$(GUILE_CFLAGS)

ETAGS_ARGS = module/curl.scm

$(EXTENSION): $(src_libextension_a_OBJECTS)
	$(AM_V_CCLD)$(CC) $(CFLAGS) $(EXTENSION_LDFLAGS) $(LDFLAGS) -o $@ \
	  $(src_libextension_a_OBJECTS) $(CURL_LIBS) $(GUILE_LIBS) $(LIBS)

# Install it as a program: Windows loads a DLL only if it is executable, and
# 'make install-strip' strips it.
install-exec-local: $(EXTENSION)
	$(MKDIR_P) "$(DESTDIR)$(guileextensiondir)"
	$(INSTALL_PROGRAM) $(EXTENSION) "$(DESTDIR)$(guileextensiondir)"

uninstall-local:
	rm -f "$(DESTDIR)$(guileextensiondir)/$(EXTENSION_PREFIX)guile-curl$(EXTENSION_EXT)"

# Make Guile load the extension from the build tree.  Guile 2.2 reads only
# LTDL_LIBRARY_PATH; Guile 3.0 looks in GUILE_EXTENSIONS_PATH first.
use_built_extension = \
	GUILE_EXTENSIONS_PATH='$(abs_builddir)/src'; \
	LTDL_LIBRARY_PATH='$(abs_builddir)/src'; \
	export GUILE_EXTENSIONS_PATH LTDL_LIBRARY_PATH;

#################
# Guile Modules #
#################

dist_guilemodule_DATA = \
 module/curl.scm

if GUILD
module/curl.go: $(EXTENSION)

guileobject_DATA = \
  $(dist_guilemodule_DATA:%.scm=%.go)

# Install the compiled .go files after the .scm sources, also with
# 'make -j install': Guile ignores a .go file that is older than its
# source.  (The variable keeps Automake from treating this as a
# replacement for its own rule.)
guile_install_go_files = install-guileobjectDATA
$(guile_install_go_files): install-dist_guilemoduleDATA

GUILEC_FLAGS = \
 -O2 \
 -Warity-mismatch \
 -Wformat \
 -Wmacro-use-before-definition \
 -Wunbound-variable \
 --load-path=$(abs_srcdir)/module \
 --load-path=$(abs_builddir)/module

.scm.go:
	$(use_built_extension) \
	GUILE_AUTO_COMPILE=0 \
	$(GUILD) compile --target="$(host)" $(GUILEC_FLAGS) \
	-o "$@" "$<"
endif

#################
#     Tests     #
#################

TEST_EXTENSIONS = .scm

AM_TESTS_ENVIRONMENT = $(use_built_extension)

TESTS = \
  test/bytevectors.scm \
  test/setopt.scm \
  test/stress.scm \
  test/getinfo.scm \
  test/regression.scm \
  test/path-stat.scm

SCM_LOG_DRIVER = \
  $(GUILE) --no-auto-compile \
   -L $(abs_srcdir)/module \
   -L $(abs_builddir)/module \
   $(top_srcdir)/build-aux/test-driver.scm

LOG_DRIVER = \
  $(top_srcdir)/build-aux/test-driver

check_PROGRAMS = check_type

check_type_SOURCES = \
	test/check_type.c \
	$(src_libextension_a_SOURCES)
check_type_CFLAGS = $(CURL_CFLAGS) $(GUILE_CFLAGS)
check_type_LDADD = $(CURL_LIBS) $(GUILE_LIBS)

TESTS += check_type

.PHONY: test
test: check

#################
#   Variables   #
#################

CLEANFILES = $(EXTENSION) $(guileobject_DATA)

EXTRA_DIST = \
	AUTHORS \
	NEWS \
	README.md \
	COPYING \
	TODO \
	m4/guile.m4 \
	build-aux/texinfo.tex \
	build-aux/ar-lib build-aux/compile build-aux/missing \
	build-aux/test-driver build-aux/test-driver.scm \
	build-aux/config.rpath \
	$(TESTS) \
	test/profile.scm


SUFFIXES =
