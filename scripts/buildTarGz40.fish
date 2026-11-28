#!/usr/bin/env fish
# ArangoDB 4.0+: TAR.GZ packages exactly like the CircleCI nightly packages,
# made by the source's own scripts/packaging/build-targz.sh from build/install:
#   arangodb4e-linux-<v>_<arch>.tar.gz         server
#   arangodb4e-client-linux-<v>_<arch>.tar.gz  client tools
#   arangodb4e-dbg-linux-<v>_<arch>.tar.gz     debug symbols of stripped binaries
# Output goes to $INNERWORKDIR (work/), from where Jenkins collects it.

if test "$ENTERPRISEEDITION" != "On"
  echo "fatal, ArangoDB $ARANGODB_VERSION_MAJOR.$ARANGODB_VERSION_MINOR is packaged as enterprise edition only"
  exit 1
end

set -l strip "$PACKAGE_STRIP"
if test -z "$strip"
  set strip ExceptArangod
end

cd $INNERWORKDIR/ArangoDB
and env EDITION=enterprise PACKAGE_STRIP=$strip PACKAGES_OUT=$INNERWORKDIR ARCH=$ARCH \
    bash scripts/packaging/build-targz.sh
