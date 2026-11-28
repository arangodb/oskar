#!/usr/bin/env fish
# ArangoDB 4.0+: prepare the Docker build contexts the same way the CircleCI
# nightly does (job build-nightly-docker-image), from build/install:
#   FIPS=On   $INNERWORKDIR/docker40/core-fips     server only, FIPS build
#   otherwise $INNERWORKDIR/docker40/core          server only (arangod, starter, rclone)
#             $INNERWORKDIR/docker40/client-tools  client tools only
# Each context holds the source's scripts/docker/deploy files plus the
# stripped and pruned install tree. Runs in the build image (binutils).

set -l SRC $INNERWORKDIR/ArangoDB
set -l OUT $INNERWORKDIR/docker40
set -l DEPLOY $SRC/scripts/docker/deploy
set -l STRIP $SRC/scripts/packaging/strip-install-tree.sh

set -xg EDITION enterprise
set -xg PACKAGE_STRIP ExceptArangod

# the server images ship no client tools (they are in arangodb/client-tools)
function pruneServer
  set -l tree $argv[1]
  for tool in arangobackup arangodump arangoexport arangoimport arangoinspect arangorestore arangosh arangovpack
    rm -f $tree/usr/bin/$tool $tree/etc/arangodb4/$tool.conf
  end
  rm -rf $tree/usr/share/man/man1 $tree/usr/share/arangodb4/js
end

# the client image ships the client tools only, like the TAR.GZ client bundle
function pruneClient
  set -l tree $argv[1]
  rm -rf $tree/usr/sbin \
         $tree/usr/bin/arangodb \
         $tree/usr/share/arangodb4/js/server \
         $tree/usr/share/arangodb4/arangodb-update-db \
         $tree/var
  rm -f $tree/etc/arangodb4/arangod.conf \
        $tree/etc/arangodb4/arango-init-database.conf \
        $tree/etc/arangodb4/arango-secure-installation.conf
  find $tree/usr/share/man -type f \( -name 'arangod.8' -o -name 'arangodb.8' -o -name 'arango-dfdb.8' -o -name 'rcarangod.8' \) -delete 2>/dev/null
  true
end

test -d $SRC/build/install
or begin ; echo "fatal, $SRC/build/install does not exist" ; exit 1 ; end
test -d $DEPLOY
or begin ; echo "fatal, $DEPLOY does not exist" ; exit 1 ; end

rm -rf $OUT
and if test "$FIPS" = "On"
  mkdir -p $OUT/core-fips
  and cp -a $DEPLOY/. $OUT/core-fips/
  and cp -a $SRC/build/install $OUT/core-fips/install
  and bash $STRIP $OUT/core-fips/install
  and pruneServer $OUT/core-fips/install
else
  mkdir -p $OUT/core $OUT/client-tools
  and cp -a $DEPLOY/. $OUT/core/
  and cp -a $DEPLOY/. $OUT/client-tools/
  and cp -a $SRC/build/install $OUT/core/install
  and bash $STRIP $OUT/core/install
  and cp -a $OUT/core/install $OUT/client-tools/install-client
  and pruneServer $OUT/core/install
  and pruneClient $OUT/client-tools/install-client
end
