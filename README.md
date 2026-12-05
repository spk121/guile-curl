# guile-curl

[![Ubuntu 22.04](https://github.com/spk121/guile-curl/actions/workflows/ubuntu-22-04.yml/badge.svg?branch=master)](https://github.com/spk121/guile-curl/actions/workflows/ubuntu-22-04.yml)
[![Ubuntu 24.04](https://github.com/spk121/guile-curl/actions/workflows/ubuntu-24-04.yml/badge.svg?branch=master)](https://github.com/spk121/guile-curl/actions/workflows/ubuntu-24-04.yml)
[![Debian GNU/Hurd](https://github.com/spk121/guile-curl/actions/workflows/hurd-amd64.yml/badge.svg?branch=master)](https://github.com/spk121/guile-curl/actions/workflows/hurd-amd64.yml)

guile-curl is a project that has procedures that allow Guile to do
client-side URL transfers, like requesting documents from http or ftp
servers.  It is based on the libcurl library.

## Version

This is guile-curl version 1.0.1.  Starting with 1.0.0, guile-curl uses
semantic versioning (MAJOR.MINOR.MICRO): the major number changes for
incompatible changes, the minor number for new features, and the micro
number for bug fixes.  See [NEWS](NEWS) for the changes in each release.

## Building

This is an autotools build, so usually building is a
`./configure && make && make install` sort of thing.  It requires
Guile 3.0 or 2.2 and libcurl 7.76.0 or later.

If trying to build this from the repository instead of a tarball, you'll
need to run `./bootstrap` first.  It runs `autoreconf -vi`, but tells it
not to run autopoint, which some versions of autoreconf run even though
guile-curl does not use gettext for translations.

Building from the repository requires gettext to be installed (on some
systems, the `autopoint` package is enough).  guile-curl does not use
gettext itself.  It is needed only because Guile's own Autoconf macros
in `guile.m4` (copied into `m4/guile.m4`) call
`AC_LIB_LINKFLAGS_FROM_LIBS`, which is defined in gettext's
`lib-link.m4`.  Building from a release tarball does not require
gettext.

## Installing

By default, the Guile module, its compiled form and the extension
library are installed in the directories that Guile reports, so that
Guile finds them without any setup; `--prefix` does not change those
three.  To install them under `--prefix` instead, following the GNU
directory layout, configure with `--with-gnu-filesystem-hierarchy`, and
then add the directories that configure reports to `GUILE_LOAD_PATH`,
`GUILE_LOAD_COMPILED_PATH` and `GUILE_EXTENSIONS_PATH`.

## Contact

Mike Gran <spk121@yahoo.com>

## Documentation

The manual is online at <https://spk121.github.io/guile-curl/>.  Its
source is in the `doc/` directory.
